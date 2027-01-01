import TotalityUI
import Foundation
import Observation
import TotalityCore

/// A short Undo after an action: what it changed, and what to call it. It takes back that change and
/// nothing made since.
public struct MailUndo: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let label: String
    let before: [UUID: MailMarks]
    let after: [UUID: MailMarks]
    /// A sender the action blocked, who wasn't blocked before it.
    var unblocks: String?
}

/// The Mail screens' state. Changes land on screen first, then go to the store, and a change the store
/// can't take because the device is offline waits here and says so.
@MainActor
@Observable
public final class MailModel {
    public enum Phase: Equatable {
        case loading(MailDownload?)
        case noKey, failed, ready
        case noAccount, waitingForBackup, keyConflict
    }

    /// Confirm only the copies shown when the sheet opened. A restore or new arrival may race it.
    func deleteTrashed(_ rows: [MailConversation]) async {
        let approved = Set(rows.flatMap(\.messages).map(\.id))
        let current = mailbox.messages.filter { approved.contains($0.id) && $0.marks.folder == .trash }
        guard !current.isEmpty else { return }
        endSelecting()
        await eraseNow(Set(current.map(\.id)))
    }

    public internal(set) var phase = Phase.loading(nil) {
        didSet { if (phase == .ready) != (oldValue == .ready) { alertRevision += 1 } }
    }
    public internal(set) var mailbox = Mailbox() {
        // Any change, in place or whole, drops the lists grouped from the old one.
        didSet {
            grouped.removeAll(keepingCapacity: true)
            if mailbox.outsideAccounts.map(\.id) != oldValue.outsideAccounts.map(\.id)
                || !mailbox.messages.elementsEqual(oldValue.messages, by: {
                    $0.id == $1.id && $0.conversationID == $1.conversationID
                        && $0.outsideAccount?.id == $1.outsideAccount?.id && $0.marks.folder == $1.marks.folder
                }) {
                alertRevision += 1
            }
        }
    }
    /// Conversations already grouped from `mailbox`, by what was asked for. Grouping 6,000 messages
    /// takes about 23 ms (76 ms with a search), and a render asks up to three times.
    @ObservationIgnored private var grouped: [GroupedKey: [MailConversation]] = [:]
    private struct GroupedKey: Hashable {
        let place: MailPlace
        let query: String
        let filter: MailAccountFilter
        var filters: Set<InboxFilter> = []
        var selecting = false
    }
    public private(set) var isOffline = false
    /// Which outside account is downloading, and how far it's got. Nil when none is.
    public private(set) var outsideDownload: OutsideDownload?
    /// Totality mail coming down from the server, while it does.
    public private(set) var download: MailDownload?
    /// Totality's server is being asked for new mail, behind what's already showing.
    public private(set) var isChecking = false
    private(set) var checkedMailbox = false {
        didSet { if checkedMailbox != oldValue { alertRevision += 1 } }
    }
    /// Totality's server couldn't be reached on the last check, while stored mail stayed on screen.
    public private(set) var checkFailed = false
    /// Checks in a row that were offline or failed. Syncs are quiet, so a problem is mentioned only once
    /// it has lasted this many.
    public private(set) var troubledChecks = 0
    /// Message IDs confirmed permanently erased from this mailbox.
    public private(set) var deletedMessageIDs: Set<UUID> = [] {
        didSet { if deletedMessageIDs != oldValue { alertRevision += 1 } }
    }
    /// True once outside accounts have been enumerated on a non-offline refresh, even when empty,
    /// so disconnecting the last outside account still resolves its alerts as `.gone`.
    public private(set) var outsideAccountsKnown = false {
        didSet { if outsideAccountsKnown != oldValue { alertRevision += 1 } }
    }
    /// Monotonic revision advanced only when alert-relevant Mail state actually changes.
    public private(set) var alertRevision = 0
    /// Optional authoritative server lookup for whether a missing message ID still exists.
    @ObservationIgnored public var authoritativeMessageExists: (@Sendable (UUID) async -> Bool?)?

    public func markMessageDeleted(_ id: UUID) {
        deletedMessageIDs.insert(id)
    }
    public static let lastingChecks = 3
    public var problemHasLasted: Bool { troubledChecks >= Self.lastingChecks }
    /// Outside syncs in a row that came back with a problem.
    private var troubledOutside = 0
    /// The outside accounts' problems, once they've lasted.
    public var lastingOutsideProblems: [String] { troubledOutside >= Self.lastingChecks ? outsideProblems : [] }
    /// What went wrong with outside accounts on the last download, one line each.
    public private(set) var outsideProblems: [String] = []
    private(set) var isDownloadingOutside = false
    /// The sync under way, which anything else asking for one waits on.
    @ObservationIgnored private var syncing: Task<Void, Never>?
    /// Searching outside accounts for older mail: nil until asked, then how it went for `query`.
    public private(set) var outsideSearch: OutsideSearchState?
    public private(set) var undo: MailUndo?
    /// Drafts and folders waiting out their Undo.
    @ObservationIgnored public private(set) var heldDrafts = HeldDeletions("mail.draft")
    @ObservationIgnored public private(set) var heldFolders = HeldDeletions("mail.folder")
    var lastDeliveryMessageID: UUID?
    var lastDelivery: [MailDeliveryRow] = []

    /// What the last send saved about each address, or nothing. Once someone else has answered in the
    /// conversation, nothing is still waiting for a reply.
    func sentStatus(for message: MailMessage) -> [MailDeliveryRow] {
        guard lastDeliveryMessageID == message.id else { return [] }
        let mine = [mailbox.address, message.outsideAccount?.address].compactMap { $0 }
        let answered = mailbox.messages.contains { other in
            other.conversationID == message.conversationID && other.date > message.date
                && !mine.contains { MailDraft.isMe(other.from, $0) }
        }
        return answered ? lastDelivery.filter { $0.status != .waiting } : lastDelivery
    }
    public var notice: String?
    private var expiredGmail: [UUID: String] = [:]
    private(set) var reconnecting: UUID?

    #if DEBUG
    public func applyDebugSavedInbox(failed: Bool) {
        guard !hasDebugMailbox else { return }
        applyDebugSample()
        checkFailed = failed
        isOffline = !failed
    }

    var debugToday: Date?
    var hasDebugMailbox = false
    var openedDebugList = false
    var debugDestination: MailDebugDestination?
    var sampleArticleID: UUID?
    var sampleFiles: [UUID: Data] = [:]
    var sampleRepair: OutsideAccountLabel?
    #endif

    var gmailRepairs: [OutsideAccountLabel] {
        #if DEBUG
        if let sampleRepair, mailbox.outsideAccounts.contains(sampleRepair) { return [sampleRepair] }
        #endif
        guard outside != nil else { return [] }
        return mailbox.outsideAccounts.filter { $0.provider == .gmail && expiredGmail[$0.id] != nil }
    }

    var otherOutsideProblems: [String] {
        let shown = gmailRepairs.compactMap { expiredGmail[$0.id] }
        return outsideProblems.filter { !shown.contains($0) }
    }

    func reconnectGmail(_ id: UUID, signingIn web: @escaping OutsideWebSignIn) async {
        #if DEBUG
        if sampleRepair?.id == id {
            sampleRepair = nil
            return
        }
        #endif
        guard !isDownloadingOutside, reconnecting == nil, let outside, gmailRepairs.contains(where: { $0.id == id }) else { return }
        reconnecting = id
        defer { reconnecting = nil }
        await outside.load()
        guard let account = outside.accounts.first(where: { $0.id == id && $0.provider == .gmail }) else {
            notice = "Couldn’t open this Gmail account. Try again."
            return
        }
        guard await outside.allowChanges(account, signingIn: web) else {
            if let problem = outside.notice { notice = problem }
            return
        }
        await downloadOutside(afterSignIn: true)
    }

    public var place = MailPlace.inbox {
        didSet { inboxFilters = [] }
    }
    public var query = ""
    var searchingMail = false

    func closeListPage() {
        if isSelecting { endSelecting() }
        else if searchingMail {
            query = ""
            searchingMail = false
            outsideSearch = nil
        } else { place = .inbox }
    }

    var pushedConversationID: UUID?

    public var showsInboxControls: Bool {
        pushedConversationID == nil && !isSelecting && !searchingMail && place != .folder(.trash)
    }

    var selectionTitle: String { "\(selected.count) selected" }

    func selectRange(from first: UUID, through last: UUID, addingTo initial: Set<UUID>) {
        let rows = conversations
        guard let start = rows.firstIndex(where: { $0.id == first }),
              let end = rows.firstIndex(where: { $0.id == last }) else { return }
        isSelecting = true
        let range = initial.union(rows[min(start, end)...max(start, end)].map(\.id))
        selection = range.intersection(conversations.map(\.id))
    }

    func listedConversation(_ id: UUID) -> MailConversation? {
        if place == .inbox && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let messages = mailbox.messages.filter { $0.conversationID == id && place.shows($0) }
            return messages.isEmpty ? nil : MailConversation(id: id, messages: messages)
        }
        return mailbox.conversation(id, in: place)
    }
    /// A conversation the home page asked to open. Mail opens it in the Inbox and clears this.
    public var requestedConversation: UUID?
    public var requestedMessage: MailMessageReference?
    var requestedDraftID: UUID?
    public var requestedMailboxID: UUID?
    /// A reply the home page asked for. Mail opens compose with it started and clears this; it still
    /// sends only on the person's press.
    public var requestedReply: UUID?
    /// Addresses another module asked to write to, such as Mail on a contact card or a label's Mail all.
    /// Mail opens a new message to them and clears this; nothing is sent without the person's press.
    public var requestedRecipients: [String]?
    public var requestedContactCopy: String?
    /// The person's own Contacts, through the registry, for names and address suggestions. In memory only.
    public var people: (any PeopleLookup)?
    /// Which unread conversation the big square shows, once Next has been pressed. Nil is the newest.
    public var homeShown: UUID?
    public var isSelecting = false
    public var selection = Set<UUID>()

    @ObservationIgnored public let store: any MailStore
    /// The module that keeps a saved attachment. It needs the content key, so it arrives after the key does.
    public var receiver: (any ContentReceiver)?
    public var readerAttachments: (any ReaderAttachmentSource)?
    /// Makes tasks from mail, through the registry (issue 123, step 4).
    @ObservationIgnored public var taskMaker: (any TaskMaker)?
    @ObservationIgnored public var onSentToReader: (() -> Void)?
    @ObservationIgnored public var onOpenInReader: ((ContentRef) -> Void)?
    private var readerReceipts: [UUID: ContentRef] = [:]
    private var savingAttachments: Set<UUID> = []
    private var mailboxIsCurrent = true
    /// Messages still reading a file, by draft, even after their sheet closed.
    @ObservationIgnored var attachingComposers: [MailDraft.ID: MailComposer] = [:]

    // A sign-out attempt revokes pending presses even if the sign-out itself fails.
    private(set) var sendGeneration = UUID()

    public func cancelQueuedSends() {
        sendGeneration = UUID()
    }

    func retire() {
        cancelQueuedSends()
        mailboxIsCurrent = false
        store.retireSynchronously()
        people = nil
        receiver = nil
        readerAttachments = nil
        requestedContactCopy = nil
        onOpenInReader = nil
        onSentToReader = nil
        readerReceipts.removeAll()
    }
    @ObservationIgnored public let rules = MailRules()
    /// Outside accounts beside the Totality address, when the store can keep them.
    @ObservationIgnored public let outside: OutsideAccountsModel?

    /// What changed on this device while a fetch was out. The fetched copy is older, so these go on top.
    private struct Since {
        var marks: [UUID: MailMarks] = [:]
        var erased = Set<UUID>()
        var settings = false
        var drafts = false
    }

    private var waitingMarks: [UUID: MailMarks] = [:]
    private var waitingErase = Set<UUID>()
    private var settingsWait = false
    private var since: [UUID: Since] = [:]
    private let now: @Sendable () -> Date

    public init(store: any MailStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
        outside = (store as? any OutsideAccountStore).map { OutsideAccountsModel(store: $0) }
        wireHeld()
    }

    func use(_ drafts: HeldDeletions, _ folders: HeldDeletions) {
        heldDrafts = drafts
        heldFolders = folders
        wireHeld()
    }

    private func wireHeld() {
        heldDrafts.delete = { [weak self] id in
            guard let self, mailboxIsCurrent, let id = UUID(uuidString: id) else { return false }
            #if DEBUG
            if hasDebugMailbox {
                mailbox.drafts.removeAll { $0.id == id }
                return true
            }
            #endif
            do {
                try await store.discard(draft: id)
            } catch {
                notice = "That draft didn't delete. Mail will try again."
                return false
            }
            mailbox.drafts.removeAll { $0.id == id }
            draftsChanged()
            return true
        }
        heldFolders.delete = { [weak self] id in
            guard let self, mailboxIsCurrent, phase == .ready else { return false }
            if let folder = mailbox.settings.folders.first(where: { $0.id.uuidString == id }) { await remove(folder) }
            return true
        }
    }

    /// What the screens list: the ones on their way out aren't there.
    public var shownDrafts: [MailDraft] { mailbox.drafts.filter { !heldDrafts.hides($0.id.uuidString) } }
    public func isShown(_ folder: MailFolder) -> Bool {
        guard case .own(let id) = folder else { return true }
        return !heldFolders.hides(id.uuidString)
    }

    public func discardWithUndo(_ draft: MailDraft) {
        guard mailboxIsCurrent else { return }
        heldDrafts.hold(draft.id.uuidString, said: "Draft discarded")
    }

    /// Its mail goes to Archive once Undo is over.
    public func removeWithUndo(_ folder: MailOwnFolder) {
        guard mailboxIsCurrent else { return }
        if place == .folder(.own(folder.id)) { place = .inbox }
        heldFolders.hold(folder.id.uuidString, said: "Removed “\(folder.name)”")
    }

    /// A message selection names one local message, independent of its thread and the inbox filter.
    public func messageForAsk(_ reference: MailMessageReference) -> MailMessage? {
        mailbox.messages.first { $0.id == reference.id }
    }

    /// Whose mail the list shows. Only the folders split by account; other places show everyone's.
    public var accountFilter = MailAccountFilter.all {
        didSet { endSelecting() }
    }

    enum InboxFilter: String, CaseIterable {
        case unread = "Unread", starred = "Starred", file = "Has a file"

        func includes(_ conversation: MailConversation) -> Bool {
            switch self {
            case .unread: conversation.isUnread
            case .starred: conversation.isStarred
            case .file: conversation.hasAttachments
            }
        }
    }

    var inboxFilters: Set<InboxFilter> = [] {
        didSet { endSelecting() }
    }

    func toggleInboxFilter(_ filter: InboxFilter) {
        if !inboxFilters.insert(filter).inserted { inboxFilters.remove(filter) }
    }

    public var conversations: [MailConversation] {
        let key = GroupedKey(place: place, query: query, filter: shownFilter, filters: inboxFilters, selecting: isSelecting)
        if let known = grouped[key] { return known }
        let fresh = conversations(in: mailbox)
        grouped[key] = fresh
        return fresh
    }

    /// Use the normal folder, search and account filters after Ask has removed disallowed messages.
    public func conversationsForAsk(in scopedMailbox: Mailbox) -> [MailConversation] {
        conversations(in: scopedMailbox)
    }

    private func conversations(in mailbox: Mailbox) -> [MailConversation] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = place == .inbox && !term.isEmpty
            ? mailbox.searchableConversations().filter { $0.matches(term) }
            : mailbox.conversations(in: place, matching: term)
        #if DEBUG
        if isSelecting, let sampleArticleID { all.removeAll { $0.id == sampleArticleID } }
        #endif
        guard case .folder = place else { return all }
        let account = shownFilter
        let filters = place == .inbox ? inboxFilters : []
        guard account != .all || !filters.isEmpty else { return all }
        return all.filter { conversation in
            (account == .all || conversation.messages.contains(where: account.includes))
                && filters.allSatisfy { $0.includes(conversation) }
        }
    }

    /// The filter, or All once the account it picked has gone.
    var shownFilter: MailAccountFilter {
        if case .outside(let id) = accountFilter, !mailbox.outsideAccounts.contains(where: { $0.id == id }) { return .all }
        return accountFilter
    }

    public var placeName: String { mailbox.name(of: place) }

    // MARK: The home page

    /// The Inbox's newest conversations, for the home tiles. Nothing outside the Inbox shows there.
    public func homeConversations(_ limit: Int) -> [MailConversation] {
        Array(inboxConversations.prefix(limit))
    }

    /// The whole Inbox, grouped once per change.
    var inboxConversations: [MailConversation] {
        let key = GroupedKey(place: .inbox, query: "\u{0}home", filter: .all)
        if let known = grouped[key] { return known }
        let fresh = mailbox.conversations(in: .inbox)
        grouped[key] = fresh
        return fresh
    }

    /// What's saved on the device, shown without touching the network, so the tile has mail the moment
    /// the launch screen goes. Does nothing once Mail has something to show.
    public func showStored() async {
        #if DEBUG
        guard !hasDebugMailbox else { return }
        #endif
        guard phase != .ready, let cached = await store.cached(), phase != .ready else { return }
        mailbox = merged(cached, here: Since())
        phase = .ready
    }

    /// Showing the stored inbox makes the tile ready before the first live check.
    public func warmForHome() async {
        guard mailboxIsCurrent, !isChecking, phase != .ready || !checkedMailbox else { return }
        await refresh()
    }

    public var homeUnread: Int { mailbox.unreadCount(in: .inbox) }

    /// How many senders the small tile lists under the count.
    static let glanceSenders = 3

    /// The small tile's lines: how much is unread, then who wrote the newest conversations, each of which
    /// opens. Mail loads from the home page, so it says it's checking until then. A problem with the key
    /// or the account is shown in Mail itself, never on the home page.
    public var glance: ModuleGlance {
        guard phase == .ready else {
            // Only while a check is really out. A mailbox that isn't loading never claims it is.
            if case .loading = phase, isChecking { return ModuleGlance(lines: ["Checking your mail"], isQuiet: true) }
            return ModuleGlance(lines: ["Open inbox"], isQuiet: true)
        }
        let unread = homeUnread
        let count = unread == 0 ? "No unread mail" : unread == 1 ? "1 unread" : "\(unread) unread"
        let shown = glanceConversations
        let senders = shown.map { $0.sender(me: mailbox.address).displayName }
        let targets: [NotificationTarget?] = shown.isEmpty ? [] : [nil] + shown.map {
            NotificationTarget(module: .mail, kind: "conversation", item: $0.id.uuidString)
        }
        return ModuleGlance(lines: [count] + senders, isQuiet: unread == 0, lineTargets: targets)
    }

    private var glanceConversations: [MailConversation] {
        Array(inboxConversations.filter { !$0.isUnreadable }.prefix(Self.glanceSenders))
    }

    /// What a line of the small tile opens. The first line counts, so it opens Mail itself.
    public func glanceConversation(at line: Int) -> UUID? {
        guard phase == .ready, line > 0 else { return nil }
        let shown = glanceConversations
        return shown.indices.contains(line - 1) ? shown[line - 1].id : nil
    }

    /// Asked for from the home page. The Inbox is where it lives, so that's where it opens.
    public func requestFromHome(_ conversation: UUID) {
        request(conversation, in: .inbox)
    }

    /// Opens a conversation in the place that lists it, such as Archive or Sent for a search result.
    public func request(_ conversation: UUID, in place: MailPlace) {
        requestedMessage = nil
        self.place = place
        searchingMail = false
        query = ""
        requestedConversation = conversation
    }

    public func request(_ reference: MailMessageReference) {
        guard let message = messageForAsk(reference) else {
            // Retain across cache misses so subsequent syncs resolve the exact email (HOME-18, cause 3).
            requestedMessage = reference
            return
        }
        request(message.conversationID, in: .folder(message.marks.folder))
        requestedMessage = reference
    }

    public func dismissRequestedMessage() {
        requestedMessage = nil
        requestedMailboxID = nil
    }

    /// Mail in the home search: every conversation on this device outside Spam and Trash, matched the
    /// way the Mail list matches. Nothing leaves the device.
    public func searchHits(_ query: String) -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard phase == .ready, !terms.isEmpty else { return [] }
        return mailbox.searchableConversations()
            .filter { conversation in terms.allSatisfy { conversation.matches($0) } }
            .prefix(Self.searchLimit)
            .map { conversation in
                SearchHit(
                    module: .mail, itemID: conversation.id.uuidString, title: conversation.subject,
                    detail: conversation.latest.from.name.isEmpty ? conversation.latest.from.address : conversation.latest.from.name,
                    date: conversation.latest.date
                )
            }
    }

    /// Where a search result opens: the folder its newest message is in.
    public func requestFromSearch(_ conversation: UUID) {
        let folder = mailbox.messages.last { $0.conversationID == conversation }?.marks.folder ?? .inbox
        let place = MailPlace.folder(folder)
        request(conversation, in: mailbox.conversation(conversation, in: place) != nil ? place : .inbox)
    }

    static let searchLimit = 50
    public var today: Date {
        #if DEBUG
        if let debugToday { return debugToday }
        #endif
        return now()
    }

    /// How many changes are still on their way.
    public var waiting: Int {
        Set(waitingMarks.keys).union(waitingErase).count + (settingsWait ? 1 : 0)
    }

    func retryMailbox() async {
        #if DEBUG
        if hasDebugMailbox {
            if phase == .failed { phase = .ready }
            checkFailed = false
            return
        }
        #endif
        await refresh()
    }

    /// Concurrent checks wait for the same refresh.
    public func refresh() async {
        #if DEBUG
        guard !hasDebugMailbox else { return }
        #endif
        if let syncing {
            await syncing.value
            return
        }
        let task = Task { await self.load() }
        syncing = task
        await task.value
        syncing = nil
    }

    /// Whatever changed here while the fetch was out stays changed. What's already on the device shows
    /// first, so nothing waits on the network.
    public func load() async {
        #if DEBUG
        guard !hasDebugMailbox else { return }
        #endif
        var clock = MailClock("load")
        isChecking = true
        defer {
            clock.done()
            isChecking = false
        }
        if phase != .ready {
            if let cached = await store.cached() {
                mailbox = merged(cached, here: Since())
                phase = .ready
            } else {
                phase = .loading(nil)
            }
            clock.mark("stored mail shown")
        }
        let fetch = UUID()
        since[fetch] = Since()
        defer {
            since[fetch] = nil
            download = nil
        }
        do {
            let opening = try await store.open { [weak self] download in
                Task { @MainActor in self?.showProgress(download) }
            }
            mailbox = merged(opening.mailbox, here: since[fetch] ?? Since())
            isOffline = opening.isOffline
            checkedMailbox = !opening.isOffline
            if !opening.isOffline { outsideAccountsKnown = true }
            phase = .ready
            checkFailed = false
            troubledChecks = opening.isOffline ? troubledChecks + 1 : 0
            download = nil
            isChecking = false
            clock.mark("Totality mail")
            await heldDrafts.finishLeftOver()
            await heldFolders.finishLeftOver()
            await emptyTrash()
            if !isOffline { await sendWaiting() }
            clock.mark("waiting changes")
            await downloadOutside()
            clock.mark("outside accounts")
            // Resolve any message reference that arrived before sync finished, requiring a mailbox match when specified (#6).
            if let pendingRef = requestedMessage, requestedConversation == nil, let found = messageForAsk(pendingRef) {
                if let wantedMailbox = requestedMailboxID {
                    guard found.outsideAccount?.id == wantedMailbox else { return }
                    requestedMailboxID = nil
                }
                request(found.conversationID, in: .folder(found.marks.folder))
                requestedMessage = pendingRef
            }
        } catch MailStoreError.noKey {
            phase = .noKey
        } catch MailStoreError.noAccount {
            phase = .noAccount
        } catch MailStoreError.waitingForBackup {
            if mailbox.address.isEmpty, let address = await store.address() { mailbox.address = address }
            phase = .waitingForBackup
        } catch MailStoreError.keyConflict {
            phase = .keyConflict
        } catch {
            // Mail that's already showing stays, with a line saying the check didn't go through.
            if phase == .ready, !mailbox.messages.isEmpty {
                checkFailed = true
                troubledChecks += 1
            } else {
                phase = .failed
            }
        }
    }

    /// What the store had, with every change made here since it was asked kept on top.
    private func merged(_ stored: Mailbox, here: Since) -> Mailbox {
        var fresh = stored
        fresh.apply(waitingMarks.merging(here.marks) { _, new in new })
        fresh.remove(waitingErase.union(here.erased))
        if here.settings || settingsWait { fresh.settings = mailbox.settings }
        if here.drafts { fresh.drafts = mailbox.drafts }
        return fresh
    }

    /// Instant Gmail sync: keeps each Gmail watch going, or stops them while it's off.
    public func keepGmailWatching(_ plan: GmailPushPlan) async {
        await store.keepGmailWatching(plan)
    }

    /// A push said a Gmail inbox changed. Fetches, and returns the notifications for what's new.
    /// What was here before is the baseline: with nothing to compare against, it notifies nothing rather
    /// than everything unread.
    public func refreshForPush(details: Bool) async -> [NewMailNote] {
        let before = phase == .ready ? mailbox : await store.cached()
        await refresh()
        guard let before, phase == .ready else { return [] }
        return NewMailNote.notes(before: before, after: mailbox, details: details)
    }

    /// New mail from outside accounts, straight from each provider. Totality mail is already showing by
    /// now, so this never holds it up.
    private func downloadOutside(afterSignIn: Bool = false) async {
        guard !isDownloadingOutside, reconnecting == nil || afterSignIn else { return }
        isDownloadingOutside = true
        defer {
            isDownloadingOutside = false
            outsideDownload = nil
        }
        let fetch = UUID()
        since[fetch] = Since()
        defer { since[fetch] = nil }
        guard let result = await store.downloadOutside(progress: { [weak self] download in
            Task { @MainActor in self?.outsideDownload = download }
        }) else {
            expiredGmail = [:]
            outsideProblems = []
            troubledOutside = 0
            return
        }
        var fresh = merged(result.mailbox, here: since[fetch] ?? Since())
        fresh.isFull = mailbox.isFull
        mailbox = fresh
        expiredGmail = result.expiredGmail
        outsideProblems = result.problems
        troubledOutside = result.problems.isEmpty ? 0 : troubledOutside + 1
    }

    /// Asks each outside account for older mail matching the search, from the person's press. What's
    /// found is downloaded and joins the mailbox; the search itself still runs on the device.
    public func searchOutside() async {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, outsideSearch?.isSearching != true else { return }
        #if DEBUG
        if hasDebugMailbox {
            outsideSearch = OutsideSearchState(query: query, isSearching: false)
            return
        }
        #endif
        let before = Set(mailbox.messages.map(\.id))
        outsideSearch = OutsideSearchState(query: query, isSearching: true)
        let fetch = UUID()
        since[fetch] = Since()
        defer { since[fetch] = nil }
        guard let result = await store.searchOutside(query) else {
            outsideSearch = OutsideSearchState(query: query, isSearching: false)
            return
        }
        var fresh = merged(result.mailbox, here: since[fetch] ?? Since())
        fresh.isFull = mailbox.isFull
        mailbox = fresh
        let found = mailbox.messages.filter { !before.contains($0.id) }.count
        outsideSearch = OutsideSearchState(query: query, isSearching: false, found: found, problems: result.problems)
    }

    /// Starts over from the store, forgetting anything that was waiting.
    public func reopen() async {
        waitingMarks = [:]
        waitingErase = []
        settingsWait = false
        isOffline = false
        checkedMailbox = false
        undo = nil
        phase = .loading(nil)
        await load()
    }

    private func showProgress(_ download: MailDownload) {
        self.download = download
        if case .loading = phase { phase = .loading(download) }
    }

    private func emptyTrash() async {
        let expired = mailbox.expired(at: now())
        if !expired.isEmpty { await eraseNow(expired) }
    }

    private func sendWaiting() async {
        guard waiting > 0 else { return }
        let marks = waitingMarks
        let erased = waitingErase
        let settings = settingsWait
        waitingMarks = [:]
        waitingErase = []
        settingsWait = false
        if !marks.isEmpty { await keep(marks) }
        if !erased.isEmpty { await erase(erased) }
        if settings { await keep(mailbox.settings) }
    }

    // MARK: Sorting

    public func perform(_ action: MailAction, on conversations: [MailConversation]) async {
        let changed = mailbox.marks(after: action, on: conversations, now: now())
        guard !changed.isEmpty else { return }
        undo = MailUndo(label: label(action, count: conversations.count), before: previous(changed), after: changed)
        endSelecting()
        change(changed)
        await keep(changed)
    }

    /// Opening a conversation reads it. That isn't an action, so it offers no Undo.
    public func markRead(_ conversation: MailConversation) async {
        let changed = mailbox.marks(after: .markRead, on: [conversation], now: now())
        guard !changed.isEmpty else { return }
        change(changed)
        await keep(changed)
    }

    public func block(_ sender: MailAddress) async {
        let changed = mailbox.marksAfterBlocking(sender)
        let isNew = !mailbox.settings.blockedSenders.contains(sender.key)
        undo = MailUndo(
            label: "Blocked \(sender.displayName)", before: previous(changed), after: changed,
            unblocks: isNew ? sender.key : nil
        )
        endSelecting()
        change(changed)
        mailbox.settings.blockedSenders.insert(sender.key)
        settingsChanged()
        await keep(changed)
        await keep(mailbox.settings)
    }

    /// Blocking someone in Social or Messages covers their Totality address here. Unblocking leaves mail that
    /// already went to Spam where it is. False when Mail couldn't be opened to change it.
    @discardableResult
    public func setPersonBlocked(_ username: String, _ blocked: Bool) async -> Bool {
        await showStored()
        if phase != .ready { await warmForHome() }
        guard phase == .ready else { return phase == .noAccount }
        let sender = MailAddress(name: "", address: MailDomain.address(for: username))
        guard mailbox.settings.blockedSenders.contains(sender.key) != blocked else { return true }
        if blocked {
            let changed = mailbox.marksAfterBlocking(sender)
            change(changed)
            mailbox.settings.blockedSenders.insert(sender.key)
            settingsChanged()
            await keep(changed)
        } else {
            mailbox.settings.blockedSenders.remove(sender.key)
            settingsChanged()
        }
        await keep(mailbox.settings)
        return true
    }

    /// Puts back what the action changed, where it's still as the action left it.
    public func undoLast() async {
        guard let undo else { return }
        self.undo = nil
        var restored: [UUID: MailMarks] = [:]
        for message in mailbox.messages {
            guard let before = undo.before[message.id], let after = undo.after[message.id] else { continue }
            let marks = message.marks.undoing(after, back: before)
            if marks != message.marks { restored[message.id] = marks }
        }
        change(restored)
        await keep(restored)
        if let sender = undo.unblocks, mailbox.settings.blockedSenders.contains(sender) {
            mailbox.settings.blockedSenders.remove(sender)
            settingsChanged()
            await keep(mailbox.settings)
        }
    }

    public func dismissUndo(_ shown: MailUndo.ID) {
        if undo?.id == shown { undo = nil }
    }

    /// Can't be undone, so the screens ask first.
    public func deleteForever(_ conversations: [MailConversation]) async {
        let ids = Set(conversations.flatMap { $0.messages.map(\.id) })
        guard !ids.isEmpty else { return }
        endSelecting()
        await eraseNow(ids)
    }

    private func eraseNow(_ ids: Set<UUID>) async {
        deletedMessageIDs.formUnion(ids)
        mailbox.remove(ids)
        for fetch in since.keys { since[fetch]?.erased.formUnion(ids) }
        await erase(ids)
    }

    private func change(_ marks: [UUID: MailMarks]) {
        mailbox.apply(marks)
        for fetch in since.keys { since[fetch]?.marks.merge(marks) { _, new in new } }
    }

    private func settingsChanged() {
        for fetch in since.keys { since[fetch]?.settings = true }
    }

    private func previous(_ changed: [UUID: MailMarks]) -> [UUID: MailMarks] {
        var before: [UUID: MailMarks] = [:]
        for message in mailbox.messages where changed[message.id] != nil { before[message.id] = message.marks }
        return before
    }

    private func label(_ action: MailAction, count: Int) -> String {
        let done = switch action {
        case .archive: "Archived"
        case .trash: "Moved to Trash"
        case .reportSpam: "Reported as spam"
        case .move(let folder): "Moved to \(mailbox.name(of: folder))"
        case .markRead: "Marked as read"
        case .markUnread: "Marked as unread"
        case .star: "Starred"
        case .unstar: "Star removed"
        }
        return count > 1 ? "\(done): \(count) conversations" : done
    }

    // MARK: Selecting

    public func beginSelecting(_ conversation: MailConversation? = nil) {
        isSelecting = true
        selection = conversation.map { [$0.id] } ?? []
    }

    public func endSelecting() {
        isSelecting = false
        selection = []
    }

    public func toggle(_ conversation: MailConversation) {
        if selection.remove(conversation.id) == nil { selection.insert(conversation.id) }
    }

    public var selected: [MailConversation] {
        conversations.filter { selection.contains($0.id) }
    }

    // MARK: Folders

    public func addFolder(named name: String) async {
        guard let name = usableName(name) else { return }
        mailbox.settings.folders.append(MailOwnFolder(name: name))
        settingsChanged()
        await keep(mailbox.settings)
    }

    public func rename(_ folder: MailOwnFolder, to name: String) async {
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != folder.name.lowercased(),
              let name = usableName(name),
              let index = mailbox.settings.folders.firstIndex(of: folder)
        else { return }
        mailbox.settings.folders[index].name = name
        settingsChanged()
        await keep(mailbox.settings)
    }

    /// Its mail goes to Archive, so removing a folder never removes a message.
    public func remove(_ folder: MailOwnFolder) async {
        var changed: [UUID: MailMarks] = [:]
        for message in mailbox.messages where message.marks.folder == .own(folder.id) {
            var marks = message.marks
            marks.folder = .archive
            changed[message.id] = marks
        }
        if place == .folder(.own(folder.id)) { place = .inbox }
        change(changed)
        mailbox.settings.folders.removeAll { $0.id == folder.id }
        settingsChanged()
        await keep(changed)
        await keep(mailbox.settings)
    }

    private func usableName(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let taken = mailbox.settings.folders.map(\.name) + MailPlace.builtIn.map(mailbox.name(of:))
        guard !taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            notice = "You already have a folder called \(name)."
            return nil
        }
        return name
    }

    // MARK: Images and attachments

    func setAlwaysLoadPictures(_ enabled: Bool) async {
        mailbox.settings.alwaysLoadPictures = enabled
        settingsChanged()
        await keep(mailbox.settings)
    }

    func unblockAddress(_ address: String) async {
        guard mailboxIsCurrent, mailbox.settings.blockedSenders.remove(address) != nil else { return }
        settingsChanged()
        await keep(mailbox.settings)
    }

    public func alwaysLoadImages(from sender: MailAddress) async {
        mailbox.settings.alwaysLoadImages.insert(sender.key)
        settingsChanged()
        await keep(mailbox.settings)
    }

    public func data(of attachment: MailAttachment) async -> Data? {
        #if DEBUG
        if hasDebugMailbox { return sampleFiles[attachment.id] }
        #endif
        do {
            return try await store.data(of: attachment.id)
        } catch MailStoreError.noKey {
            notice = "Unlock Mail to open this attachment."
            return nil
        } catch {
            notice = "\(attachment.name) didn't open. Try again."
            return nil
        }
    }

    func calendarInviteData(_ attachment: MailAttachment) async -> Data? {
        guard mailboxIsCurrent, phase == .ready, attachment.isCalendarInvite else { return nil }
        let bytes = await data(of: attachment)
        return mailboxIsCurrent && !Task.isCancelled ? bytes : nil
    }

    public var canSaveToReader: Bool { receiver != nil }

    func isSavingToReader(_ attachment: MailAttachment) -> Bool {
        savingAttachments.contains(attachment.id)
    }

    @discardableResult
    public func saveToReader(_ attachment: MailAttachment) async -> ContentRef? {
        guard mailboxIsCurrent, !savingAttachments.contains(attachment.id) else { return nil }
        guard let receiver else {
            notice = "Unlock the Reader to save this attachment."
            return nil
        }
        savingAttachments.insert(attachment.id)
        defer { savingAttachments.remove(attachment.id) }
        notice = nil
        do {
            if let receipt = readerReceipts[attachment.id], let current = try await receiver.current(receipt) {
                return mailboxIsCurrent ? current : nil
            }
            guard mailboxIsCurrent, let data = await data(of: attachment), mailboxIsCurrent else { return nil }
            let ref = try await receiver.receive(file: data, named: attachment.name)
            guard mailboxIsCurrent else { return nil }
            readerReceipts[attachment.id] = ref
            onSentToReader?()
            notice = "Saved \(attachment.name) to the Reader."
            return ref
        } catch {
            if mailboxIsCurrent { notice = "\(attachment.name) didn’t save to the Reader. Try again." }
            return nil
        }
    }

    func openInReader(_ receipt: ContentRef) async {
        guard mailboxIsCurrent, let receiver else { return }
        do {
            let current = try await receiver.current(receipt)
            guard mailboxIsCurrent else { return }
            if let current { onOpenInReader?(current) }
            else { notice = "This Reader copy is no longer available." }
        } catch {
            if mailboxIsCurrent { notice = "The Reader couldn’t open this file. Try again." }
        }
    }

    // MARK: Writing

    /// Written under new messages from here on. Messages already written keep what they have.
    public func setSignature(_ signature: String, for sender: OutsideAccountLabel? = nil) async {
        let signature = signature.trimmingCharacters(in: .whitespacesAndNewlines)
        guard signature != mailbox.settings.signature(for: sender) else { return }
        if let sender {
            mailbox.settings.outsideSignatures[sender.address.lowercased()] = signature
        } else {
            mailbox.settings.signature = signature
        }
        settingsChanged()
        await keep(mailbox.settings)
    }

    /// Emptying an existing draft is an edit. Only Discard removes it.
    public func save(_ draft: MailDraft) async {
        _ = await saveForReminder(draft)
    }

    func saveForReminder(_ draft: MailDraft) async -> Bool {
        guard mailboxIsCurrent, !draft.isEmpty || mailbox.drafts.contains(where: { $0.id == draft.id }) else { return false }
        mailbox.drafts.removeAll { $0.id == draft.id }
        mailbox.drafts.insert(draft, at: 0)
        draftsChanged()
        #if DEBUG
        if hasDebugMailbox { return true }
        #endif
        do {
            try await store.save(draft)
            return mailboxIsCurrent && mailbox.drafts.contains(where: { $0.id == draft.id })
        } catch {
            notice = "Your draft didn't save. Copy anything you need before leaving it."
            return false
        }
    }

    public func discard(_ draft: MailDraft) async {
        guard mailboxIsCurrent else { return }
        mailbox.drafts.removeAll { $0.id == draft.id }
        draftsChanged()
        #if DEBUG
        guard !hasDebugMailbox else { return }
        #endif
        do {
            try await store.discard(draft: draft.id)
        } catch {
            notice = "That draft didn't delete. It'll come back when Mail next opens."
        }
    }

    /// Sends now. The screens give their few seconds of Undo before calling this, and only from a
    /// press. Whoever didn't get it stays on the draft, which is still here, and the result says why.
    public func send(_ draft: MailDraft) async throws -> MailSendResult {
        guard mailboxIsCurrent, !Task.isCancelled else { throw MailStoreError.noAccount }
        #if DEBUG
        guard !hasDebugMailbox else { throw MailStoreError.noAccount }
        #endif
        let result = try await store.send(draft)
        guard mailboxIsCurrent else { return result }
        lastDeliveryMessageID = result.sent
        lastDelivery = result.recipients.map { MailDeliveryRow(subject: draft.subject, recipient: $0) }
        mailbox.drafts.removeAll { $0.id == draft.id }
        if let remaining = result.remaining { mailbox.drafts.insert(remaining, at: 0) }
        draftsChanged()
        await load()
        return result
    }

    private func draftsChanged() {
        for fetch in since.keys { since[fetch]?.drafts = true }
    }

    // MARK: The store

    private func keep(_ marks: [UUID: MailMarks]) async {
        #if DEBUG
        guard !hasDebugMailbox else { return }
        #endif
        guard !marks.isEmpty else { return }
        do {
            try await store.save(marks)
        } catch MailStoreError.offline {
            isOffline = true
            waitingMarks.merge(marks) { _, new in new }
        } catch {
            notice = "That didn't save. It'll look right again when Mail next opens."
        }
    }

    private func keep(_ settings: MailSettings) async {
        #if DEBUG
        guard !hasDebugMailbox else { return }
        #endif
        do {
            try await store.save(settings)
        } catch MailStoreError.offline {
            isOffline = true
            settingsWait = true
        } catch {
            notice = "That didn't save. It'll look right again when Mail next opens."
        }
    }

    private func erase(_ ids: Set<UUID>) async {
        #if DEBUG
        guard !hasDebugMailbox else { return }
        #endif
        do {
            try await store.erase(ids)
        } catch MailStoreError.offline {
            isOffline = true
            waitingErase.formUnion(ids)
        } catch {
            notice = "That didn't delete. It'll come back when Mail next opens."
        }
    }
}
