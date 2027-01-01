import CoreGraphics
import Foundation
import Observation
import TotalityCore
import TotalityUI

/// The conversation list and requests for whoever is signed in. A different sign-in gets a fresh
/// connection with its own stores, so one account never sees another's chats.
@MainActor
@Observable
public final class MessagesModel {
    public enum Phase: Equatable, Sendable {
        case idle
        /// Signing in and doing the first sync.
        case loading
        case ready
        case failed(String)
        /// This build can't run Messages, with the reason.
        case unavailable(String)
    }

    public private(set) var alertRevision = 0
    public internal(set) var phase: Phase = .idle {
        didSet { if (phase == .ready) != (oldValue == .ready) { alertRevision += 1 } }
    }
    public internal(set) var refreshFailed = false
    public var openAtFirstUnreadChat: String?
    public private(set) var removedRooms: Set<String> = [] {
        didSet { if removedRooms != oldValue { alertRevision += 1 } }
    }
    #if DEBUG
    @ObservationIgnored public var skipsAutomaticLoad = false
    #endif
    /// Chat IDs currently waiting out the 5-second Undo delete window (MSG-06).
    public private(set) var pendingDeletedChats: Set<String> = []
    @ObservationIgnored private var pendingDeleteTasks: [String: Task<Void, Never>] = [:]
    /// The last chat delete queued for Undo, so the banner can bring it back whole.
    public private(set) var undoDeleteChatInfo: (id: String, title: String)?

    /// Use the SDK's encrypted store. Never merge stale copies of a redacted event.
    public func searchMessageWords(_ query: String) async -> [MessageSearchResult] {
        await searchPage(query, through: 1).results
    }

    func searchPage(_ query: String, through page: Int) async -> MessageSearchPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return MessageSearchPage() }
        #if DEBUG
        if skipsAutomaticLoad { return MessageSearchPage(results: visibleMatches(sampleMatches(trimmed))) }
        #endif
        guard let service else { return MessageSearchPage(failed: true) }
        let mine = generation
        let snapshot = await service.searchMessagePage(trimmed, throughPage: max(1, page))
        guard mine == generation, !Task.isCancelled else { return MessageSearchPage() }
        return MessageSearchPage(results: visibleMatches(snapshot.results), hasMore: snapshot.hasMore,
                                 failed: snapshot.failed, watch: snapshot.watch)
    }

    /// The displayed snapshot can outlive access to a chat or a disappearing message.
    func openSearchHit(_ hit: MessageSearchResult, now: Date = Date()) -> String? {
        guard phase == .ready, hit.eventID.hasPrefix("$"),
              !visibleMatches([hit], now: now).isEmpty else { return nil }
        searchTarget = (room: hit.roomID, event: hit.eventID, thread: nil)
        return hit.roomID
    }

    /// Who wrote a match, as the chat itself names them.
    func senderName(of hit: MessageSearchResult) -> String {
        hit.senderName == userID ? "You" : people.name(ofMatrixID: hit.senderName)
    }

    /// The chats a search looks in. A message arriving in one of them doesn't change it.
    var searchedChats: Set<String> { Set(filtered("").map(\.id)).subtracting(removedRooms) }

    func visibleMatches(_ hits: [MessageSearchResult], now: Date = Date()) -> [MessageSearchResult] {
        let allowed = searchedChats
        var seen = Set<String>()
        return hits.filter { hit in
            allowed.contains(hit.roomID) && (hit.expiresAt ?? .distantFuture) > now && seen.insert(hit.id).inserted
        }.sorted { $0.timestamp > $1.timestamp }
    }

    /// Marks a chat deleted **locally only** after the 5-second Undo window (MSG-06 / C1).
    /// Never calls `leave` and never tells other members. Membership changes are reserved for confirmed Leave.
    func scheduleDeleteChat(_ chat: ChatSummary, defaults: UserDefaults, delay: Duration = .seconds(NoticeDuration.undo)) {
        undoDeleteChatInfo = (id: chat.id, title: chat.title)
        // The Undo interval delays the write, not the boundary for new messages.
        let cutoff = max(Date(), chat.lastActivity ?? .distantPast)
        pendingDeletedChats.insert(chat.id)
        pendingDeleteTasks[chat.id]?.cancel()
        pendingDeleteTasks[chat.id] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.pendingDeletedChats.contains(chat.id) else { return }
            self.pendingDeletedChats.remove(chat.id)
            self.pendingDeleteTasks.removeValue(forKey: chat.id)
            if self.undoDeleteChatInfo?.id == chat.id { self.undoDeleteChatInfo = nil }
            if let latest = self.chats.first(where: { $0.id == chat.id })?.lastActivity,
               latest > cutoff { return }
            ChatPlacement.setDeleted(chat.id, true, defaults, at: cutoff)
            self.alertRevision += 1
        }
    }

    /// Cancels a pending chat delete within the Undo window and restores the chat whole.
    public func undoDeleteChat(_ chatID: String) {
        pendingDeleteTasks.removeValue(forKey: chatID)?.cancel()
        pendingDeletedChats.remove(chatID)
        if undoDeleteChatInfo?.id == chatID { undoDeleteChatInfo = nil }
    }

    func clearUnreadMark(_ id: String) {
        guard ChatPlacement.manuallyUnread(placementDefaults).contains(id) else { return }
        ChatPlacement.setManuallyUnread(id, false, placementDefaults)
        alertRevision += 1
    }

    /// Marks a chat read or unread (MSG-34 / C2).
    public func setRead(_ chat: ChatSummary, read: Bool, defaults: UserDefaults) async {
        if read {
            ChatPlacement.setManuallyUnread(chat.id, false, defaults)
            alertRevision += 1
            if let idx = chats.firstIndex(where: { $0.id == chat.id }) {
                chats[idx].unread = 0
                chats[idx].mentions = 0
            }
            await service?.markChatRead(chat.id)
        } else {
            ChatPlacement.setManuallyUnread(chat.id, true, defaults)
            alertRevision += 1
        }
    }

    /// Chats open on this iPhone, followed for the Outbox, and what closed chats left unsent.
    /// Leaves a group's channel for the group it belongs to. The app sets it, so Messages never imports Groups.
    @ObservationIgnored public var backToGroup: ((String) -> Void)?
    /// Looks up and opens an exact call-history entry in Calls/People for missed-call alerts (Stage 1/4 carry).
    @ObservationIgnored public var callHistoryLookup: ((_ room: String, _ call: String) -> Bool)?
    @ObservationIgnored public var openCallHistory: ((String) -> Void)?
    /// Cancels any active alert request on user-initiated navigation inside Messages (back, opening another chat).
    @ObservationIgnored public var onManualNavigation: (() -> Void)?
    /// The commands that would open something in this group's channel. Nothing else is offered.
    @ObservationIgnored public var groupCommands: ((String) -> [ComposerSlashCommand])?
    @ObservationIgnored public var openGroupCommand: ((String, ComposerSlashCommand, String) async -> String?)?
    var liveChats: [LiveChat] = []
    /// Focused channel/message threads currently open on screen, tracked for alert lookup and retries.
    var liveThreads: [LiveChat] = []
    var localPosts: [LocalPost] = []
    /// The saved message on its way out now, which can't be cancelled any more.
    var sendingPost: UUID?
    var drainingPosts = false
    /// Files kept for a connection, in every chat, open or not.
    var waitingFiles: [WaitingFile] = []
    var drainingFiles = false
    /// How long before a file that couldn't go is tried again while Totality still seems to be online.
    var fileRetryDelay = Duration.seconds(15)
    /// One for each chat or thread, so a file on its way is known to every screen showing the chat.
    var deliveries: [String: LiveDelivery] = [:]
    var parkedOutbox: [String: [OutboxItem]] = [:]
    /// A group channel's chat from before the group changed hands, by the channel's room.
    public var earlierRooms: [String: String] = [:]
    public internal(set) var chats: [ChatSummary] = [] {
        didSet { if chats != oldValue { alertRevision += 1 } }
    }
    // Only the list needs these snippets. Never put them in ChatSummary or Home snapshots.
    var draftPreviews: [String: String] = [:]
    #if DEBUG
    var sampleDestination: MessagePicture?
    var samplePins: Set<String> = []
    #endif

    func pinnedRooms(_ defaults: UserDefaults) -> Set<String> {
        #if DEBUG
        if skipsAutomaticLoad { return samplePins }
        #endif
        return ChatPlacement.pinned(defaults)
    }

    func setRoomPinned(_ room: String, _ pinned: Bool, defaults: UserDefaults) {
        #if DEBUG
        if skipsAutomaticLoad {
            if pinned { samplePins.insert(room) } else { samplePins.remove(room) }
            return
        }
        #endif
        ChatPlacement.setPinned(room, pinned, defaults)
    }

    func loadDraftPreview(_ room: String) async {
        guard draftPreviews[room] == nil, !removedRooms.contains(room), let store = service?.composerStore else { return }
        let session = generation
        let bytes = await Task.detached(priority: .utility) {
            try? store.scoped(room: room, thread: nil).read("text")
        }.value
        guard !Task.isCancelled, session == generation, draftPreviews[room] == nil,
              chats.contains(where: { $0.id == room }), let bytes else { return }
        updateDraftPreview(room, text: String(decoding: bytes, as: UTF8.self))
    }

    func updateDraftPreview(_ room: String, text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        draftPreviews[room] = words.isEmpty ? nil : String(words.prefix(120))
    }

    private var loadedChatList = false
    public internal(set) var requests: [ChatSummary] = [] {
        didSet { if requests != oldValue { alertRevision += 1 } }
    }
    public private(set) var connection: Connection = .connecting
    public private(set) var sharedContentRevision = UUID()
    /// Someone else posted in an app-owned room, such as a group's calendar. Never a chat.
    @ObservationIgnored public var onSharedRoomPost: (@MainActor (String) -> Void)?
    /// People you've blocked, loaded when the list is opened.
    public private(set) var blockedPeople: [String] = []
    /// Everyone blocked here or in Social, for the Blocked people list.
    public var blockList: (any BlockList)?
    /// The last thing that went wrong with an action, shown until the next one.
    public var notice: String?
    /// People asking to message you whom your setting doesn't let in (issue 149, step 8).
    public internal(set) var messageRequests: [MessageRequest] = [] {
        didSet { if messageRequests != oldValue { alertRevision += 1 } }
    }
    /// Your "Who can message me", once loaded.
    public internal(set) var reach: MessageReach?
    /// Someone whose setting doesn't include you yet, so New message offers to send a request.
    public var needsRequest: String?
    /// Who your last request went to, so the screen can say it was sent.
    public var sentRequestTo: String?
    /// The setting and message requests, on Totality's server. Nil without backend settings.
    @ObservationIgnored public var privacy: (any MessagePrivacyService)?
    /// People who accepted your requests: their invite to the chat you asked for is joined at once.
    @ObservationIgnored var acceptedBy: Set<String> = []
    @ObservationIgnored var autoJoined: Set<String> = []
    /// Makes tasks from messages, through the registry (issue 123, step 4).
    @ObservationIgnored public var taskMaker: (any TaskMaker)?
    /// How a shared post or other item in a chat is drawn and opened, set by the app so Messages never imports
    /// the module that owns it.
    @ObservationIgnored public var sharedContent: SharedContentHooks?
    public internal(set) var keys: MessageKeys = .checking
    /// The secret that locks the key backup, from the recovery key. Nil until it's on this device.
    /// Asked for the account Messages is connected as, so it's never one person's secret for another.
    private let recoverySecret: @Sendable (_ account: String) async -> String?
    /// Where an account's saved profiles go. Nil keeps them in memory only.
    private let peopleFile: @Sendable (_ account: String) -> URL?

    private let account: @Sendable () async -> String?
    private let connector: MessagesConnector?
    private let unavailableReason: String?
    private(set) var service: (any MessagesService)?
    let defaults: UserDefaults
    /// Per-account defaults used for chat pins and archives (ACC-15).
    public var placementDefaults: UserDefaults
    /// The connected person's own choices, on this device.
    private(set) var shareReadAndTyping = true
    private(set) var shareTyping = true
    private(set) var newChatsDisappear = Disappearing.off

    func setShareReadAndTyping(_ on: Bool) {
        guard let userID else { return }
        // Typing keeps the choice it had, so turning one off never moves the other.
        MessagesPreferences.setShareTyping(shareTyping, defaults, user: userID)
        MessagesPreferences.setShareReadAndTyping(on, defaults, user: userID)
        shareReadAndTyping = on
    }

    func setShareTyping(_ on: Bool) {
        guard let userID else { return }
        MessagesPreferences.setShareTyping(on, defaults, user: userID)
        shareTyping = on
    }

    func setNewChatsDisappear(_ setting: Disappearing) {
        guard let userID else { return }
        MessagesPreferences.setNewChatsDisappear(setting, defaults, user: userID)
        newChatsDisappear = setting
    }

    private(set) var muteStore: MutedChats?
    public internal(set) var mutedChats = Set<String>()
    @ObservationIgnored var sendingMutes = Set<String>()
    /// Bumped on every connect, so a slow old connection can't write into a newer one's lists.
    private(set) var generation = 0
    @ObservationIgnored private var connectingTask: Task<Void, Never>?
    @ObservationIgnored private var connectingAccount: String?

    public init(
        account: @escaping @Sendable () async -> String?,
        connector: MessagesConnector?,
        unavailableReason: String? = nil,
        recoverySecret: @escaping @Sendable (_ account: String) async -> String? = { _ in nil },
        peopleFile: @escaping @Sendable (_ account: String) -> URL? = { _ in nil },
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.placementDefaults = defaults
        self.recoverySecret = recoverySecret
        self.peopleFile = peopleFile
        self.account = account
        self.connector = connector
        self.unavailableReason = unavailableReason
        // Matrix keeps the chat list live while connected, so being fresh means being connected.
        refresher.add("chats") { [weak self] in
            guard let self else { return .done }
            await self.connect()
            if case .failed(let message) = self.phase { return .failed(message) }
            return .done
        }
        refresher.add("requests") { [weak self] in
            await self?.loadPrivacy()
            return .done
        }
        // Profiles are kept for a day; a pull fetches everyone again.
        refresher.add("people") { [weak self] in
            await self?.people.refresh()
            return .done
        }
    }

    /// The public profiles of the people in your chats.
    public let people = MessagesPeople()

    /// Keeps the chat list fresh. The app runs it before Messages opens, and a pull runs it too.
    public let refresher = Refresher()

    public var userID: String? {
        #if DEBUG
        if skipsAutomaticLoad { return Self.sampleOwn }
        #endif
        return service?.userID
    }

    /// The live connection, for the app's own adapters such as shared task lists. Nil until connected.
    public var connectedService: (any MessagesService)? { phase == .ready ? service : nil }

    func currentAccountForShare() async -> String? { await account() }

    /// Connects for the signed-in account, or reconnects when the account has changed.
    public func connect() async {
        #if DEBUG
        if skipsAutomaticLoad { return }
        #endif
        if let unavailableReason {
            phase = .unavailable(unavailableReason)
            return
        }
        guard let connector else {
            phase = .unavailable("This build has no backend settings, so Messages can't connect.")
            return
        }
        let current = await account()
        if let service, service.account == current, phase == .ready { return await sendEarlierMutes() }
        if let connectingTask, connectingAccount == current {
            await connectingTask.value
            return
        }
        connectingTask?.cancel()
        let keepSaved = phase == .ready && !chats.isEmpty
        await disconnect(keepSavedChats: keepSaved)
        guard let current else {
            if keepSaved {
                refreshFailed = true
            } else {
                phase = .failed(MessagesError.notSignedIn.message)
            }
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performConnect(account: current, connector: connector)
        }
        connectingAccount = current
        connectingTask = task
        await task.value
        if connectingAccount == current {
            connectingTask = nil
            connectingAccount = nil
        }
    }

    private func performConnect(account current: String, connector: MessagesConnector) async {
        generation += 1
        let mine = generation
        let keepSaved = phase == .ready && !chats.isEmpty
        if !keepSaved { phase = .loading }
        loadedChatList = false
        VideoFiles.emptyFolder()
        do {
            let service = try await connector(current)
            guard !Task.isCancelled, mine == generation else {
                if await account() != current { try? service.composerStore?.revoke() }
                return await service.stop()
            }
            self.service = service
            // A queue that can't be read must not keep Messages from opening.
            if let store = service.composerStore { 
                localPosts = readPosts(from: store)
                waitingFiles = Self.readFiles(from: store)
            }
            muteStore = MutedChats(account: service.account, defaults: defaults)
            mutedChats = muteStore?.all ?? []
            shareReadAndTyping = MessagesPreferences.shareReadAndTyping(defaults, user: service.userID)
            shareTyping = MessagesPreferences.shareTyping(defaults, user: service.userID)
            newChatsDisappear = MessagesPreferences.newChatsDisappear(defaults, user: service.userID)
            people.open(file: peopleFile(current))
            service.observeConnection { [weak self] state in
                Task { @MainActor in
                    guard let self, mine == self.generation else { return }
                    if self.connection != state { self.sharedContentRevision = UUID() }
                    self.connection = state
                    await self.drainPosts()
                    await self.drainFiles()
                }
            }
            service.observeSharedRoomMembership { [weak self] in
                Task { @MainActor in
                    guard let self, mine == self.generation else { return }
                    self.sharedContentRevision = UUID()
                    self.alertRevision += 1
                }
            }
            service.observeSharedRoomPosts { [weak self] room in
                Task { @MainActor in
                    guard let self, mine == self.generation else { return }
                    self.alertRevision += 1
                    self.onSharedRoomPost?(room)
                }
            }
            try await service.observeChats { [weak self] all in
                Task { @MainActor in
                    guard let self, mine == self.generation else { return }
                    self.show(all)
                }
            }
            if !Task.isCancelled, mine == generation {
                refreshFailed = false
                phase = .ready
                await settleKeys()
                await drainPosts()
                Task { await drainFiles() }
                await sendEarlierMutes()
                await loadPrivacy()
            }
        } catch {
            if !Task.isCancelled, mine == generation {
                if phase == .ready && !chats.isEmpty {
                    refreshFailed = true
                } else {
                    phase = .failed(Self.describe(error))
                }
            }
        }
    }

    /// Checks the key backup again, such as after the recovery key was set up or entered.
    public func settleKeys() async {
        guard let service, phase == .ready else { return }
        let mine = generation
        if keys != .backedUp { keys = .checking }
        let result = await service.settleKeys(recoverySecret: await recoverySecret(service.account))
        if mine == generation { keys = result }
    }

    /// Repairs or replaces a backup this account's recovery secret can't open, only when the person
    /// chose Start new backup. True once history is backed up again.
    public func startNewBackup() async -> Bool {
        guard let service, phase == .ready, keys == .doesntOpen else { return false }
        let mine = generation
        guard let secret = await recoverySecret(service.account) else {
            if mine == generation { keys = .needsRecoveryKey }
            return false
        }
        let result = await service.startNewBackup(recoverySecret: secret)
        guard mine == generation else { return false }
        if result == .backedUp {
            keys = .backedUp
            return true
        }
        backupProblem = result.summary
        return false
    }

    /// Why Start new backup didn't work, shown in its sheet. The backup itself stays as it was reported.
    public var backupProblem: String?

    /// How long opening a chat waits for one this device hasn't heard of yet.
    @ObservationIgnored var arrival = Duration.seconds(12)
    /// Goes to a room an alert named that isn't a chat: a group's invitation, or one of its channels.
    @ObservationIgnored public var openElsewhere: (@MainActor (_ room: String, RoomPlace) -> Void)?
    /// The Reader, for sending what's in it and keeping what arrives.
    @ObservationIgnored public var readerAttachments: (any ReaderAttachmentSource)?
    @ObservationIgnored public var readerReceiver: (any ContentReceiver)?
    @ObservationIgnored public var onOpenInReader: ((ContentRef) -> Void)?

    /// Keeps a received file in the Reader and opens it. One already kept opens that copy.
    func openInReader(_ message: ChatMessage, named name: String, from chat: ChatModel) async -> Bool {
        guard let service, let receiver = readerReceiver else { return false }
        let account = service.account, key = "messages.readerCopies.\(account)"
        var copies = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        do {
            if let id = copies[message.id].flatMap(UUID.init(uuidString:)) {
                let kept = ContentRef(module: .reader, kind: .file, id: id, keyRef: .crk(objectID: id), preview: .init(title: name))
                if let current = try await receiver.current(kept) {
                    guard self.service === service else { return false }
                    onOpenInReader?(current)
                    return true
                }
            }
            guard let bytes = await chat.downloadFile(message) else { return false }
            let ref = try await receiver.receive(file: bytes, named: name)
            guard self.service === service else { return false }
            copies[message.id] = ref.id.uuidString
            defaults.set(copies, forKey: key)
            onOpenInReader?(ref)
            return true
        } catch {
            chat.notice = "Couldn’t open this in the Reader. Try again."
            return false
        }
    }

    /// Ensures the sync service is running when woken in the background by a push notification.
    public func wakeSync() async {
        await service?.wakeSync()
        await sendEarlierMutes()
    }

    /// Before the app is suspended, so no write to the message store is left half done.
    public func pauseSync() async {
        await service?.pauseSync()
    }

    /// Stops this account's connection once someone else, or no one, is signed in, so a signed-out
    /// account's chats don't keep syncing or showing.
    public func checkAccount() async {
        guard let service else { return }
        if await account() != service.account { await disconnect() }
    }

    /// Stops syncing and forgets the lists. Pass `keepSavedChats: true` during reconnect so saved rows
    /// stay visible and tappable until live sync replaces them or fails inline.
    public func disconnect(keepSavedChats: Bool = false) async {
        searchTarget = nil
        connectingTask?.cancel()
        connectingTask = nil
        connectingAccount = nil
        generation += 1
        draftPreviews.removeAll()
        #if DEBUG
        samplePins.removeAll()
        #endif
        muteStore = nil
        if !keepSavedChats {
            mutedChats = []
            chats = []
            pendingDeleteTasks.values.forEach { $0.cancel() }
            pendingDeleteTasks.removeAll()
            pendingDeletedChats.removeAll()
            undoDeleteChatInfo = nil
            VoicePlaybackController.shared.stop()
        }
        sendingMutes = []
        keys = .checking
        loadedChatList = false
        requests = []
        messageRequests = []
        reach = nil
        needsRequest = nil
        sentRequestTo = nil
        acceptedBy = []
        autoJoined = []
        connection = .connecting
        sharedContentRevision = UUID()
        people.close()
        closeHome()
        selectedAskChat = nil
        requestedAppointmentSource = nil
        clearContactDraft()
        liveChats = []
        parkedOutbox = [:]
        localPosts = []
        drainingPosts = false
        deliveries.values.forEach { $0.delivery?.changed = nil; $0.delivery?.cancel() }
        deliveries = [:]
        waitingFiles = []
        drainingFiles = false
        if let service {
            self.service = nil
            do { try service.composerStore?.revoke() }
            catch { notice = "Couldn’t remove saved message drafts." }
            await service.stop()
        }
        if !keepSavedChats { phase = .idle }
    }

    public func accept(_ request: ChatSummary) async { await act { try await $0.accept(request.id) } }
    public func decline(_ request: ChatSummary) async { await act { try await $0.decline(request.id) } }
    public func block(_ request: ChatSummary) async {
        guard let service else { return }
        do {
            notice = nil
            try await service.block(request.id)
        } catch {
            notice = Self.describe(error)
            return
        }
        if let person = request.from { await extendBlock(person, by: service.account) }
    }

    /// Social and Mail follow. If they can't be reached, they catch up when the app next connects.
    @discardableResult
    private func extendBlock(_ person: String, by account: String) async -> Bool {
        do { try await blockList?.extendFromMessages(MessagesUsername.display(person).lowercased(), by: account) } catch {
            notice = "Blocked. Social isn't connected, so it follows when it is."
            return false
        }
        return true
    }

    enum BlockResult { case everywhere, messagesOnly, failed(String) }

    /// The one way a person is blocked from Messages: their Matrix account first, then Social and Mail.
    func makeBlock(person: String, leaving chat: String?) async -> BlockResult {
        guard let service else { return .failed("Messages is still connecting. Try again in a moment.") }
        do {
            try await service.block(person: person, leaving: chat)
        } catch {
            return .failed(Self.describe(error))
        }
        return await extendBlock(person, by: service.account) ? .everywhere : .messagesOnly
    }

    private enum ChatStart {
        case opened(String)
        case requestNeeded(String)
        case failed(String)
        case superseded
    }

    /// The chat's ID, ready to open, or nil with the existing request flow or notice.
    public func startChat(with typed: String) async -> String? {
        notice = nil
        needsRequest = nil
        sentRequestTo = nil
        switch await resolveChatStart(typed) {
        case .opened(let chat): return chat
        case .requestNeeded(let username): needsRequest = username
        case .failed(let message): notice = message
        case .superseded: break
        }
        return nil
    }

    /// Messages may still be idle when opened from Contacts or Social.
    public func connectForLinkedChatIfNeeded() async {
        guard service == nil, phase == .idle else { return }
        await connect()
    }

    /// Contacts and Social keep any failure on their own screen. A link never sends a request.
    public func startChatFromLink(with typed: String) async -> Result<String, MessagesError> {
        if connection == .offline { return .failure(.offline) }
        return switch await resolveChatStart(typed) {
        case .opened(let chat): .success(chat)
        case .requestNeeded: .failure(.failed("Open Messages to send this person a request."))
        case .failed(let message): .failure(.failed(message))
        case .superseded: .failure(.failed("Messages couldn’t open this chat. Try again."))
        }
    }

    private func resolveChatStart(_ typed: String) async -> ChatStart {
        guard let username = MessagesUsername.normalized(typed) else {
            return .failed(MessagesError.notAUsername.message)
        }
        guard let service else {
            switch phase {
            case .unavailable(let reason), .failed(let reason): return .failed(reason)
            case .loading: return .failed("Messages is still connecting. Try again in a moment.")
            case .idle, .ready: return .failed(MessagesError.notSignedIn.message)
            }
        }
        if MessagesUsername.display(service.userID) == username {
            return .failed(MessagesError.ownUsername.message)
        }
        let current = generation
        if !hasChat(with: username), let answer = await reachAnswer(for: username) {
            guard current == generation, !Task.isCancelled else { return .superseded }
            switch answer {
            case .allowed: break
            case .ask: return .requestNeeded(username)
            case .asked: return .failed("Your request to @\(username) is waiting for them to accept.")
            case .unknown: return .failed(MessagesError.noSuchPerson.message)
            }
        }
        guard current == generation, !Task.isCancelled else { return .superseded }
        do {
            let known = Set(chats.map(\.id))
            let chat = try await service.startChat(with: username)
            guard current == generation, !Task.isCancelled else { return .superseded }
            if !known.contains(chat) { await applyNewChatDefault(to: chat) }
            return current == generation && !Task.isCancelled ? .opened(chat) : .superseded
        } catch {
            return current == generation && !Task.isCancelled ? .failed(Self.describe(error)) : .superseded
        }
    }

    /// Gives a chat you just made your "new chats" timer, if you picked one.
    func applyNewChatDefault(to chat: String) async {
        let setting = MessagesPreferences.newChatsDisappear(defaults, user: userID)
        guard setting != .off, let service, let channel = try? await service.openChat(chat) else { return }
        defer { channel.close() }
        do {
            try await channel.setDisappearing(setting)
        } catch {
            notice = "The chat started, but its disappearing timer didn't go on. Turn it on from the chat's timer button."
        }
    }

    /// Sends a camera or library video into a chat. True once it's queued. The file is removed either way.
    public func sendVideo(
        _ original: URL,
        to chat: String,
        viewOnce: Bool = false,
        seconds: Int = ViewOnce.defaultDurationSeconds,
        caption: String? = nil
    ) async -> Bool {
        defer { try? FileManager.default.removeItem(at: original) }
        guard let service else { return false }
        if viewOnce, chats.first(where: { $0.id == chat })?.isChannel == true {
            notice = "Photos that open once can't be sent to broadcast channels."
            return false
        }
        do {
            notice = nil
            var video = try await (viewOnce ? VideoPrep.prepareOnce(original) : VideoPrep.prepare(original))
            video.viewOnce = viewOnce
            video.onceSeconds = seconds
            let cleanCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
            video.caption = (cleanCaption?.isEmpty == false) ? cleanCaption : nil
            defer { try? FileManager.default.removeItem(at: video.file) }
            let channel = try await service.openChat(chat)
            defer { channel.close() }
            if viewOnce, channel.channelAccess != nil {
                notice = "Photos that open once can't be sent to broadcast channels."
                return false
            }
            try await channel.sendVideo(video, replyingTo: nil)
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// Who a photo or video can be sent to: a chat in the list that isn't a broadcast channel, or a group's
    /// channel, which the list doesn't hold, by the name the group gave it.
    func onceRecipient(_ id: String) -> (name: String, isGroup: Bool)? {
        if let chat = chats.first(where: { $0.id == id }) {
            return chat.isChannel ? nil : (people.title(of: chat), chat.isGroup)
        }
        return managedChats[id].map { ($0, true) }
    }

    /// Sends one photo or video to one or more 1:1/group chats. Broadcast channels are skipped.
    /// Returns the chat IDs that succeeded.
    public func sendOnceBatch(
        photo: Data? = nil,
        videoURL: URL? = nil,
        to chatIDs: [String],
        pickedFor picked: [String: String] = [:],
        viewOnce: Bool = true,
        seconds: Int = ViewOnce.defaultDurationSeconds,
        caption: String? = nil
    ) async -> [String] {
        // Kept if nobody got it, so Send can be tried again. The composer deletes it when it's cancelled.
        var sent: [String] = []
        defer { if let videoURL, !sent.isEmpty { VideoFiles.remove(videoURL) } }
        guard let service else { return [] }
        let people = people(in: chatIDs).merging(picked) { _, picked in picked }
        let allowedIDs = chatIDs.filter { id in
            chats.first(where: { $0.id == id })?.isChannel != true
        }
        guard !allowedIDs.isEmpty else {
            notice = viewOnce ? "Photos that open once can't be sent to broadcast channels." : "No chats selected."
            return []
        }
        let cleanCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalCaption = (cleanCaption?.isEmpty == false) ? cleanCaption : nil
        notice = nil
        do {
            if let photo {
                var prepared = try await Task.detached(priority: .userInitiated) { try PhotoPrep.prepare(photo) }.value
                prepared.viewOnce = viewOnce
                prepared.onceSeconds = seconds
                prepared.caption = finalCaption
                let ready = prepared
                sent = await sendEach(allowedIDs, people: people, viewOnce: viewOnce, through: service) { try await $0.sendPhoto(ready, replyingTo: nil) }
            } else if let videoURL {
                var prepared = try await (viewOnce ? VideoPrep.prepareOnce(videoURL) : VideoPrep.prepare(videoURL))
                prepared.viewOnce = viewOnce
                prepared.onceSeconds = seconds
                prepared.caption = finalCaption
                defer { VideoFiles.remove(prepared.file) }
                let ready = prepared
                sent = await sendEach(allowedIDs, people: people, viewOnce: viewOnce, through: service) { try await $0.sendVideo(ready, replyingTo: nil) }
            }
        } catch {
            notice = Self.describe(error)
        }
        return sent
    }

    /// One chat failing doesn't stop the rest, and never hides the ones it already reached.
    private func sendEach(
        _ ids: [String], people: [String: String], viewOnce: Bool, through service: any MessagesService, _ send: (any ChatChannel) async throws -> Void
    ) async -> [String] {
        var sent: [String] = []
        for chat in ids {
            do {
                let channel = try await service.openChat(chat)
                defer { channel.close() }
                if viewOnce, channel.channelAccess != nil { continue }
                try channel.requireOnlyThem(people[chat])
                try await send(channel)
                sent.append(chat)
            } catch {
                notice = Self.describe(error)
            }
        }
        return sent
    }

    /// Starts an encrypted group from typed usernames. Its ID, or nil with `notice` saying why not.
    public func startGroup(with typed: String, name: String = "", photo: Data? = nil) async -> String? {
        guard let service else { return nil }
        do {
            notice = nil
            let names = try GroupMembers.parse(typed, own: MessagesUsername.display(service.userID))
            if let blocked = await notReachable(names) {
                notice = blocked
                return nil
            }
            let prepared = try photo.map { original in
                try GroupPhoto.prepare(original)
            }
            let chat = try await service.startGroup(with: names, name: GroupName.clean(name), photo: prepared)
            await applyNewChatDefault(to: chat)
            return chat
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    /// Only ever called after the person confirmed it. Leaves the chat with them too.
    public func block(person: String, leaving chat: String?) async -> Bool {
        notice = nil
        guard case .failed(let reason) = await makeBlock(person: person, leaving: chat) else { return true }
        notice = reason
        return false
    }

    public func loadBlocked() async {
        guard let service else { return }
        do { blockedPeople = try await service.blocked().sorted() } catch { notice = Self.describe(error) }
    }

    /// Messages' own part of an unblock. Screens go through `blockList`, which lifts all of it.
    public func unblock(_ person: String) async throws {
        guard let service else { throw MessagesError.notSignedIn }
        try await service.unblock(person)
        await loadBlocked()
    }

    /// Only ever called after the person confirmed it.
    public func leave(_ chat: String) async -> Bool {
        guard let service else { return false }
        do {
            notice = nil
            try await service.leave(chat)
            markRoomRemoved(chat)
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// Group photos for the chat list, opened once and kept small in memory.
    private let groupPhotos = PhotoMemory(limit: 60)

    public func groupPhoto(_ location: String) async -> Data? {
        if let cached = groupPhotos[location] { return cached }
        guard let service, let downloaded = try? await service.groupPhoto(location),
              let small = GroupPhoto.small(downloaded) else { return nil }
        groupPhotos[location] = small
        return small
    }

    @ObservationIgnored private weak var selectedAskChat: ChatModel?

    func selectForAsk(in chat: ChatModel) -> Bool {
        guard chat.connectionGeneration == generation, service != nil else { return false }
        selectedAskChat = chat
        return true
    }

    /// Only the open chat's locally visible timeline can supply a selected message.
    public func chatForAsk(_ selection: String) -> ChatModel? {
        guard let chat = selectedAskChat, chat.connectionGeneration == generation,
              selection.hasPrefix(chat.chatID + ":") else { return nil }
        return chat
    }

    /// Where a room is shown when that isn't Messages, so what an alert is about opens without a stop here. Nil for a chat or a
    /// request. An alert can come before Messages has connected or the room has arrived, so it waits for both, but not for long.
    public func placeElsewhere(of room: String) async -> RoomPlace? {
        guard managedChats[room] == nil, !chats.contains(where: { $0.id == room }) else { return nil }
        let deadline = ContinuousClock.now + min(arrival, .seconds(5))
        if connectedService == nil { Task { await connect() } }
        var place = RoomPlace.missing
        while !Task.isCancelled {
            if let service = connectedService { place = await service.place(of: room) }
            guard place == .missing, ContinuousClock.now < deadline else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        switch place {
        case .chat, .request, .missing: return nil
        case .groupInvite, .groupChannel, .group, .module: return place
        }
    }

    public func open(_ chat: String) async throws -> ChatModel {
        #if DEBUG
        if skipsAutomaticLoad { return sampleChat(chat) }
        #endif
        // An alert can open a chat before Messages has connected.
        if service == nil || phase != .ready { await connect() }
        guard let service else {
            if case .failed(let reason) = phase { throw MessagesError.failed(reason) }
            throw MessagesError.notSignedIn
        }
        let generation = self.generation
        // A chat an alert names may still be on its way here.
        let deadline = ContinuousClock.now + arrival
        var place = await service.place(of: chat)
        while place == .missing, ContinuousClock.now < deadline, self.generation == generation {
            try await Task.sleep(for: .milliseconds(300))
            place = await service.place(of: chat)
        }
        switch place {
        case .chat, .missing: break
        case .groupChannel where managedChats[chat] != nil, .groupInvite where managedChats[chat] != nil: break
        case .request, .groupInvite, .groupChannel, .group, .module: throw MessagesError.notAChat(place)
        }
        let channel = try await service.openChat(chat)
        guard self.generation == generation else {
            channel.close()
            throw MessagesError.notSignedIn
        }
        let model = ChatModel(channel: channel, ownUserID: service.userID, defaults: defaults,
                              delivery: delivery(room: chat, thread: nil, title: channel.title))
        follow(model)
        model.outbox = self
        model.settleBeforeRetry = { [weak self] in
            guard let self, self.generation == generation else { return false }
            await self.settleKeys()
            return self.generation == generation
        }
        model.connectionGeneration = generation
        updateDraftPreview(chat, text: model.draft)
        if let name = managedChats[chat] { model.manage(title: name) }
        if let hooks = sharedContent {
            model.sharedContent = SharedContentHooks(
                resolve: { [weak self] ref, author in
                    guard self?.generation == generation else { return .unavailable(author: author) }
                    return await hooks.resolve(ref, author)
                },
                revision: hooks.revision,
                beat: hooks.beat,
                open: { [weak self] ref, author in
                    guard self?.generation == generation else { return .unavailable(author: author) }
                    return await hooks.open(ref, author)
                },
                openAuthor: { [weak self] author in
                    guard self?.generation == generation else { return }
                    hooks.openAuthor(author)
                },
                resolveRoom: { [weak self] link in
                    guard self?.generation == generation else { return .unavailable(author: nil) }
                    let result = await hooks.resolveRoom(link)
                    return self?.generation == generation ? result : .unavailable(author: nil)
                },
                openRoom: { [weak self] link in
                    guard self?.generation == generation else { return .unavailable(author: nil) }
                    let result = await hooks.openRoom(link)
                    return self?.generation == generation ? result : .unavailable(author: nil)
                }
            )
        }
        return model
    }

    /// Sends a photo from the camera straight into a chat, without opening it. True once it's queued.
    public func sendPhoto(
        _ original: Data,
        to chat: String,
        viewOnce: Bool = false,
        seconds: Int = ViewOnce.defaultDurationSeconds,
        caption: String? = nil
    ) async -> Bool {
        guard let service else { return false }
        if viewOnce, chats.first(where: { $0.id == chat })?.isChannel == true {
            notice = "Photos that open once can't be sent to broadcast channels."
            return false
        }
        do {
            notice = nil
            var photo = try await Task.detached(priority: .userInitiated) { try PhotoPrep.prepare(original) }.value
            photo.viewOnce = viewOnce
            photo.onceSeconds = seconds
            let cleanCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
            photo.caption = (cleanCaption?.isEmpty == false) ? cleanCaption : nil
            let channel = try await service.openChat(chat)
            defer { channel.close() }
            if viewOnce, channel.channelAccess != nil {
                notice = "Photos that open once can't be sent to broadcast channels."
                return false
            }
            try await channel.sendPhoto(photo, replyingTo: nil)
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    /// Visible chats after applying the same archive/mute rule used on Messages' list and saved copy.
    private var visibleChatsForGlance: [ChatSummary] {
        ChatPlacement.arrange(filtered(""), pinned: [], archived: ChatPlacement.archived(placementDefaults), muted: mutedChats).main
    }

    /// The home tile: requests and unread chats first, then who they're from. Never message text,
    /// so nothing private shows on the home screen.
    public var glance: ModuleGlance {
        guard phase == .ready else {
            if phase == .loading { return ModuleGlance(lines: ["Loading messages…"], isQuiet: true) }
            return ModuleGlance(lines: ["View chats"], isQuiet: true)
        }
        let visible = visibleChatsForGlance
        let unread = visible.filter { $0.unread > 0 }
        var lines: [String] = []
        var targets: [NotificationTarget?] = []
        if !requests.isEmpty {
            lines.append(requests.count == 1 ? "1 request" : "\(requests.count) requests")
            targets.append(nil)
        }
        lines.append(unread.isEmpty ? "No unread messages" : unread.count == 1 ? "1 unread chat" : "\(unread.count) unread chats")
        targets.append(nil)
        let shown = glanceChats
        lines += shown.map(\.title)
        targets += shown.map { NotificationTarget(module: .messages, kind: "chat", item: $0.id) }
        return ModuleGlance(lines: lines, isQuiet: unread.isEmpty && requests.isEmpty, lineTargets: targets)
    }

    /// The chats named on the tile, in order.
    private var glanceChats: [ChatSummary] {
        let visible = visibleChatsForGlance
        let unread = visible.filter { $0.unread > 0 }
        return Array((unread.isEmpty ? visible : unread).prefix(3))
    }

    /// Which chat a line of the tile opens. The count lines at the top open Messages itself.
    public func glanceChat(at line: Int) -> String? {
        guard phase == .ready else { return nil }
        let names = glanceChats
        let first = glance.lines.count - names.count
        guard line >= first, line - first < names.count else { return nil }
        return names[line - first].id
    }

    /// A chat another part of the app asked to open, such as the home tile or search.
    public var searchTarget: (room: String, event: String, thread: String?)?
    public var requestedChat: String?
    /// Exact pending message request selected by an alert (never pushed as a regular chat).
    public var requestedRequestID: String?

    /// Populates the live Messages list from its encrypted saved copy, strictly filtering out archived
    /// chats using the live `ChatPlacement.arrange` rule so they never reappear during instant opening.
    public func applySavedChats(_ saved: [ChatSummary], archived: Set<String> = []) {
        guard phase == .idle || phase == .loading, chats.isEmpty else { return }
        chats = ChatPlacement.arrange(saved, pinned: [], archived: archived, muted: mutedChats).main
        refreshFailed = false
        phase = .ready
    }

    /// Only joined, visible conversations. Never accept a request or cross a reconnect.
    public func markAllReadFromHome() async -> Bool {
        guard let service = connectedService else { return false }
        let turn = generation
        let unread = visibleChats(archived: ChatPlacement.archived(placementDefaults)).filter { $0.unread > 0 }
        var complete = true
        for chat in unread {
            guard turn == generation, !Task.isCancelled else { return false }
            guard let channel = try? await service.openChat(chat.id) else {
                complete = false
                continue
            }
            defer { channel.close() }
            guard turn == generation, !Task.isCancelled else { return false }
            guard filtered("").contains(chat), !ChatPlacement.archived(placementDefaults).contains(chat.id) else {
                complete = false
                continue
            }
            ChatPlacement.setManuallyUnread(chat.id, false, placementDefaults)
            alertRevision += 1
            await channel.markRead(share: MessagesPreferences.shareReadAndTyping(defaults, user: service.userID))
        }
        return complete && turn == generation
    }

    /// Re-applies archive filtering on live rows when placement changes.
    public func visibleChats(archived: Set<String>) -> [ChatSummary] {
        filtered("").filter { !archived.contains($0.id) }
    }

    public func markRefreshFailed() {
        if phase == .ready { refreshFailed = true } else { phase = .failed("Couldn’t refresh messages.") }
    }

    public func applyEmptyReadyState() {
        chats = []
        requests = []
        messageRequests = []
        refreshFailed = false
        phase = .ready
    }

    public func markRoomRemoved(_ room: String) {
        removedRooms.insert(room)
        draftPreviews[room] = nil
        chats.removeAll { $0.id == room }
    }

    /// True when the exact message event or call ID is known locally (in an open chat timeline,
    /// an open focused thread timeline, or the chat summary's latest/mention event).
    public func hasLoadedEvent(room: String, event: String) -> Bool {
        let candidates = (liveChats + liveThreads).compactMap(\.model).filter { $0.chatID == room }
        for chat in candidates {
            for message in chat.messages where message.kind != .deleted {
                if message.matrixEventID == event || message.id == event || message.id.contains(event) {
                    return true
                }
            }
        }
        if let summary = chats.first(where: { $0.id == room }) {
            if summary.lastEventID == event || summary.mentionEventID == event { return true }
        }
        return false
    }

    func observeTimeline(_ chat: ChatModel) {
        if chat.timelineChanged == nil && !chat.messages.isEmpty { alertRevision += 1 }
        chat.timelineChanged = { [weak self] in self?.alertRevision += 1 }
    }

    /// Tracks a focused thread model so thread reply alerts resolve and retry as its timeline updates.
    func trackThread(_ thread: ChatModel) {
        liveThreads.removeAll { $0.model == nil || $0.model === thread }
        liveThreads.append(LiveChat(model: thread))
        observeTimeline(thread)
        let priorClose = thread.onClosing
        thread.onClosing = { [weak self, weak thread] in
            priorClose?()
            guard let self, let thread else { return }
            self.liveThreads.removeAll { $0.model === thread }
        }
    }
    /// The chat on screen, so a link opened from it can come back to it.
    public internal(set) var openedChat: String?
    public var showsListNavigation: Bool {
        #if DEBUG
        if sampleDestination != nil { return false }
        #endif
        return openedChat == nil
    }
    /// Chats another part of the app runs, such as a group's channels, by room, with the name to show.
    /// Their name, members and settings belong to that part, so the chat screen offers none of them.
    public var managedChats: [String: String] = [:] {
        didSet { if managedChats.keys != oldValue.keys { alertRevision += 1 } }
    }
    /// What such a chat belongs to, by room, to say under its name.
    public var managedDetails: [String: String] = [:]
    private var requestedAppointmentSource: AppointmentSource?

    public func requestAppointmentSource(_ source: AppointmentSource) -> Bool {
        guard hasConversation(source.chatID) == true else { return false }
        requestedAppointmentSource = source
        requestedChat = source.chatID
        return true
    }

    func takeAppointmentMessage(in chatID: String) -> String? {
        guard let source = requestedAppointmentSource else { return nil }
        requestedAppointmentSource = nil
        return source.chatID == chatID ? source.messageID : nil
    }

    public func clearAppointmentRequest() {
        requestedAppointmentSource = nil
    }

    private var pendingContactDraft: ContactDraft?

    private struct ContactDraft {
        let text: String
        let chat: String
        let owner: String
    }

    public func stageContactDraft(_ text: String, in chat: String, owner: String) -> Bool {
        guard service?.account == owner, phase == .ready, chats.contains(where: { $0.id == chat }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        pendingContactDraft = ContactDraft(text: text, chat: chat, owner: owner)
        requestedChat = chat
        return true
    }

    /// A quote opens in the chosen group channel. Sending still takes a tap.
    public func stageChannelDraft(_ text: String, in chat: String, title: String) -> Bool {
        guard let owner = service?.account, phase == .ready else { return false }
        managedChats[chat] = title
        pendingContactDraft = ContactDraft(text: text, chat: chat, owner: owner)
        requestedChat = chat
        return true
    }

    public func forgetManagedChat(_ id: String) {
        dropKept(of: id)
        managedChats[id] = nil
        if pendingContactDraft?.chat == id { pendingContactDraft = nil }
        if requestedChat == id { requestedChat = nil }
        if searchTarget?.room == id { searchTarget = nil }
        if requestedWriting == id { requestedWriting = nil }
        if homeChat?.chatID == id {
            homeChat?.close()
            homeChat = nil
        }
    }

    public func clearContactDraft() { pendingContactDraft = nil }

    func takeContactDraft(in chat: String) async -> String? {
        guard let draft = pendingContactDraft, draft.chat == chat,
              await account() == draft.owner, service?.account == draft.owner,
              pendingContactDraft?.chat == draft.chat, pendingContactDraft?.text == draft.text else { return nil }
        pendingContactDraft = nil
        return draft.text
    }
    /// The chat the home square shows, opened without marking it read (issue 127).
    public internal(set) var homeChat: ChatModel?
    /// The chat picked from the square's faces row. Nil follows the newest with something unread.
    public var homePicked: String?
    /// A chat the home square's Reply opened, to open with the keyboard up.
    public var requestedWriting: String?

    /// Chats whose name, or a person's name, matches every word. Message text is never searched or
    /// shown, so search can't put a private message on screen outside its chat.
    public func searchHits(_ query: String) -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard phase == .ready, !terms.isEmpty else { return [] }
        return chats
            .filter { chat in terms.allSatisfy { SearchText.find($0, in: chat.title) != nil } }
            .map { SearchHit(module: .messages, itemID: $0.id, title: $0.title, detail: $0.isGroup ? "Group" : "Chat", date: $0.lastActivity) }
    }

    public func filtered(_ query: String) -> [ChatSummary] {
        let query = query.trimmingCharacters(in: .whitespaces)
        _ = alertRevision
        let hidden = ChatPlacement.deleted(placementDefaults).union(pendingDeletedChats)
        let marked = ChatPlacement.manuallyUnread(placementDefaults)
        let chats = self.chats.filter { !hidden.contains($0.id) }.map { row in
            var copy = row
            if marked.contains(row.id) { copy.unread = max(1, row.unread) }
            return copy
        }
        guard !query.isEmpty else { return chats }
        return chats.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.otherPerson.map { people.name(ofMatrixID: $0).localizedCaseInsensitiveContains(query) } ?? false)
                || ($0.lastMessage?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private func show(_ all: [ChatSummary]) {
        let nextRequests = all.filter(\.isRequest).sorted(by: ChatSummary.newestFirst)
        let nextChats = all.filter { !$0.isRequest }.sorted(by: ChatSummary.newestFirst)
        let nextIDs = Set(all.map(\.id))
        if loadedChatList {
            let previousIDs = Set(chats.map(\.id)).union(requests.map(\.id))
            removedRooms.formUnion(previousIDs.subtracting(nextIDs))
        }
        removedRooms.subtract(nextIDs)
        requests = nextRequests
        ChatPlacement.restoreActive(nextChats, defaults: placementDefaults)
        let joined = Set(nextChats.map(\.id))
        draftPreviews = draftPreviews.filter { joined.contains($0.key) }
        chats = nextChats
        loadedChatList = true
        joinAcceptedRequests()
        let others = Array(Set(chats.compactMap(\.otherPerson) + chats.filter(\.isGroup).compactMap(\.lastSender)))
        if !others.isEmpty { Task { await people.want(matrixIDs: others) } }
    }

    /// An empty list can establish absence only after the connection has delivered its first list.
    public func hasConversation(_ id: String) -> Bool? {
        guard phase == .ready else { return nil }
        if chats.contains(where: { $0.id == id }) { return true }
        return loadedChatList && connection == .online ? false : nil
    }

    private func act(_ work: (any MessagesService) async throws -> Void) async {
        guard let service else { return }
        do {
            notice = nil
            try await work(service)
        } catch {
            notice = Self.describe(error)
        }
    }

    static func describe(_ error: any Error) -> String {
        (error as? MessagesError)?.message ?? "Something went wrong. Try again."
    }
}

/// Decrypted bytes ready for `OnceViewer`, which deletes temporary video files on close.
public enum OnceOpenedMedia: Sendable, Equatable {
    case photo(Data)
    case video(URL)
}

/// One open conversation: its messages, who's typing, and sending.
@MainActor
@Observable
public final class ChatModel {
    /// What the chat shows: everything, minus anything a disappearing setting has expired.
    public var messages: [ChatMessage] {
        let visible = DisappearingRule.visible(all, state: disappearingState, now: now, viewedUpTo: viewedUpTo)
        let history: [ChatMessage]
        if let threadRoot {
            history = ChannelThreads.focused(visible, root: threadRoot)
        } else {
            history = isManaged ? ChannelThreads.transcript(visible) : visible
        }
        let shown = ChatTranscript.refreshQuotes(history, all: all)
        guard !openedCountsHere.isEmpty || !savedHere.isEmpty else { return shown }
        return shown.map { message in
            var copy = message
            if let count = openedCountsHere[message.id] {
                if count >= 1 {
                    copy.opened = true
                    if let own = ownUserID, copy.openedBy[own] == nil { copy.openedBy[own] = now }
                }
                if count >= 2, let own = ownUserID, copy.replayedBy[own] == nil {
                    copy.replayedBy[own] = now
                }
            }
            if let override = savedHere[message.id] {
                copy.savedBy = override
            }
            return copy
        }
    }
    func askID(for message: ChatMessage) -> String { chatID + ":" + message.id }

    public func messageForAsk(_ selection: String) -> ChatMessage? {
        let prefix = chatID + ":"
        guard selection.hasPrefix(prefix) else { return nil }
        let eventID = selection.dropFirst(prefix.count)
        return DisappearingRule.visible(all, state: disappearingState, now: Date(), viewedUpTo: viewedUpTo)
            .first {
                $0.id == eventID && $0.kind != .deleted && !$0.viewOnce && !$0.onceGone
                    && SharedContentLink.parse($0.body)?.roomLink == nil
            }
    }

    let threadRoot: String?
    @ObservationIgnored var onThreadOpened: (@MainActor (ChatModel) -> Void)?

    func openThread(_ root: String) async throws -> ChatModel {
        let focused = try await channel.openThread(root: root)
        let shared = connectionGeneration == outbox?.generation ? outbox?.delivery(room: chatID, thread: root, title: title) : nil
        let model = ChatModel(channel: focused, ownUserID: ownUserID, defaults: defaults, threadRoot: root, delivery: shared)
        model.sharedContent = sharedContent
        model.outbox = outbox
        model.settleBeforeRetry = settleBeforeRetry
        model.connectionGeneration = connectionGeneration
        onThreadOpened?(model)
        return model
    }

    func loadThreads() async throws -> ChannelThreadPage {
        try await channel.loadThreads()
    }

    func threads(in page: [ChatMessage]) -> [ChatMessage] {
        let visible = DisappearingRule.visible(page, state: disappearingState, now: now, viewedUpTo: viewedUpTo)
        return ChannelThreads.list(messages, additional: visible)
    }

    private var pinState: ChannelPins?
    private(set) var pinsLoading = false
    private(set) var pinsFailed = false
    private(set) var updatingPin = false
    private(set) var pinUpdateFailed = false
    @ObservationIgnored private var pinTask: Task<Void, Never>?
    var pins: [ChatMessage] { pinState?.visible(in: messages, limit: isManaged ? nil : ChannelPins.maxChatPins) ?? [] }
    var canManagePins: Bool { pinState?.canManage == true && !pinsFailed }

    func isPinned(_ message: ChatMessage) -> Bool {
        guard let id = message.matrixEventID else { return false }
        return pins.contains { $0.matrixEventID == id }
    }

    func reloadPins() {
        guard threadRoot == nil, !chatClosed else { return }
        pinUpdateFailed = false
        pinTask?.cancel()
        pinsLoading = true
        pinsFailed = false
        pinTask = Task { [weak self, channel = self.channel] in
            do {
                let result = try await channel.loadPins()
                guard !Task.isCancelled else { return }
                self?.pinState = result
            } catch {
                guard !Task.isCancelled else { return }
                self?.pinState = nil
                self?.pinsFailed = true
            }
            self?.pinsLoading = false
        }
    }

    func setPin(_ message: ChatMessage, pinned: Bool) async {
        guard canManagePins, !updatingPin, message.canPin, let id = message.matrixEventID else { return }
        pinUpdateFailed = false
        updatingPin = true
        defer { updatingPin = false }
        do {
            // A single encrypted control replaces the oldest pin only on success.
            try await channel.setPin(id, pinned: pinned)
            reloadPins()
        } catch {
            pinUpdateFailed = true
        }
    }

    @ObservationIgnored var timelineChanged: (@MainActor () -> Void)?
    private var all: [ChatMessage] = [] {
        didSet {
            if !all.elementsEqual(oldValue, by: {
                $0.id == $1.id && $0.matrixEventID == $1.matrixEventID && $0.threadRoot == $1.threadRoot
                    && ($0.kind == .deleted) == ($1.kind == .deleted)
            }) { timelineChanged?() }
        }
    }
    /// Open-once open/replay counts recorded locally on this device before sync echoes back.
    private var openedCountsHere: [String: Int] = [:]
    /// Optimistic Save-in-chat / Unsave overrides before sync echoes back.
    private var savedHere: [String: String?] = [:]
    var connectionGeneration: Int?
    public let ownUserID: String?
    public private(set) var disappearingState = DisappearingState.off {
        didSet { if disappearingState != oldValue { timelineChanged?() } }
    }
    public var disappearing: Disappearing { disappearingState.setting }
    /// Who turned the current setting on, when it wasn't you.
    public var disappearingChangedBy: String? { disappearingState.changedBy }
    /// Moved on every half minute while the chat is open, so timed messages go on time.
    private var now = Date()
    private var viewedUpTo: Date?
    private var removing: Set<String> = []
    private var clock: Task<Void, Never>?
    public private(set) var typing: [String] = []
    public private(set) var loaded = false
    let delivery: ComposerDelivery
    private let draftStore: ComposerStore?
    private(set) var sendFailure: String?
    private var needsKeys = false
    @ObservationIgnored weak var outbox: MessagesModel?
    private var sendingText = false
    public var draft = "" {
        didSet {
            guard draft != oldValue else { return }
            if threadRoot == nil, let outbox, connectionGeneration == outbox.generation {
                outbox.updateDraftPreview(chatID, text: draft)
            }
            if let sendFailure, notice == sendFailure { notice = nil }
            sendFailure = nil
            needsKeys = false
            do { try draftStore?.write(draft.isEmpty ? nil : Data(draft.utf8), as: "text") }
            catch { notice = "Couldn’t save the draft on this device." }
        }
    }

    fileprivate var settleBeforeRetry: @MainActor () async -> Bool = { true }
    /// Set by the Outbox: keeps what's unsent listed after the chat closes.
    @ObservationIgnored var onClosing: (@MainActor () -> Void)?

    func sendRecording(_ url: URL, duration: TimeInterval, waveform: [Double], reply: String?) async {
        guard !chatClosed, channel.channelAccess?.canPost != false else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let id = seal(url, duration: duration, waveform: waveform) else { return }
        await sendAttachments([id], reply: reply)
    }

    /// Keeps a recording here unsent, sealed like any attachment, to send or remove later.
    func keepRecording(_ url: URL, duration: TimeInterval, waveform: [Double]) {
        _ = seal(url, duration: duration, waveform: waveform)
    }

    private func seal(_ url: URL, duration: TimeInterval, waveform: [Double]) -> UUID? {
        defer { try? FileManager.default.removeItem(at: url) }
        let name = VoiceAttachmentMeta.makeFilename(duration: duration, waveform: waveform)
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let id = delivery.add(name: name, data: data, kind: .file("audio/mp4")) else {
            notice = "Couldn’t save the voice message."
            return nil
        }
        return id
    }

    func sendAttachments(_ ids: [UUID], reply: String?) async {
        let batch = delivery.cancellation
        for (index, id) in ids.enumerated() {
            guard !Task.isCancelled, batch == delivery.cancellation,
                  let item = delivery.items.first(where: { $0.id == id && !$0.mayHaveSent }) else { return }
            // No connection, or the chat was closed before its turn: the rest goes by itself.
            if let outbox, outbox.generation == connectionGeneration, chatClosed || !outbox.isOnline {
                delivery.wait(Array(ids[index...]), reply: event(for: reply), disappearing: disappearing != .off)
                if replyingTo?.id == reply { replyingTo = nil }
                Task { await outbox.drainFiles() }
                return
            }
            if item.needsKeys {
                guard await settleBeforeRetry() else { return }
            }
            guard !Task.isCancelled, !chatClosed, batch == delivery.cancellation, channel.channelAccess?.canPost != false else { return }
            guard await delivery.deliver(id, channel: channel, reply: reply, disappearing: disappearing != .off) else {
                if delivery.waitingItems.contains(where: { $0.id == id }) {
                    delivery.wait(Array(ids[index...]), reply: event(for: reply), disappearing: disappearing != .off)
                    if let outbox { Task { await outbox.drainFiles() } }
                }
                return
            }
            if replyingTo?.id == reply { replyingTo = nil }
        }
    }

    /// The event a reply answers, which another look at this chat knows it by too.
    private func event(for reply: String?) -> String? {
        reply.map { id in messages.first { $0.id == id }?.matrixEventID ?? id }
    }

    public var notice: String?
    /// The message the next one answers, shown above the box until it's sent or cancelled.
    public var replyingTo: ChatMessage?
    private(set) var editingEvent: String?
    var editDraft = ""
    private var editMentions: [PickedMention] = []
    private(set) var savingEdit = false
    private(set) var editFailed = false

    func canEdit(_ message: ChatMessage) -> Bool {
        message.canEdit && channel.channelAccess?.canPost != false
            && !removing.contains(message.id)
            && DisappearingRule.due([message], state: disappearingState, now: Date()).isEmpty
    }

    func beginEdit(_ message: ChatMessage) {
        guard editingEvent == nil, let current = messages.first(where: { $0.id == message.id }),
              canEdit(current) else { return }
        editingEvent = current.matrixEventID
        (editDraft, editMentions) = MentionText.collapse(current.body)
    }

    func cancelEdit() {
        guard !savingEdit else { return }
        editingEvent = nil
        editDraft = ""
        editMentions = []
        editFailed = false
    }

    func saveEdit() async {
        let text = editDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !savingEdit, let event = editingEvent, !text.isEmpty else { return }
        guard let current = messages.first(where: { $0.matrixEventID == event }), canEdit(current)
        else { cancelEdit(); return }
        savingEdit = true
        do {
            try await channel.edit(eventID: event, text: MentionText.expand(text, picked: editMentions))
            savingEdit = false
            cancelEdit()
        } catch {
            savingEdit = false
            editFailed = true
        }
    }

    /// A photo is being prepared and queued.
    public private(set) var sendingPhoto = false
    private let photos = PhotoMemory()
    private(set) var photoCopyStates: [String: PhotoCopyState] = [:]
    private var chatClosed = false

    public private(set) var title: String
    /// Run by another part of the app, such as a group's channel: no rename, people, settings or leaving here.
    public private(set) var isManaged = false

    /// Shows the chat under the name another part of the app gives it, with its settings kept out.
    func manage(title name: String) {
        title = name
        isManaged = true
    }
    public private(set) var groupPhotoLocation: String?
    public var isGroup: Bool { channel.isGroup }
    public var chatID: String { channel.id }
    public var otherPerson: String? { channel.otherPerson }
    public var extraPeople: [String] { channel.extraPeople }
    /// Nil in a chat or group. In a broadcast channel, what you can do there.
    public var channelAccess: ChannelAccess? { channel.channelAccess }
    public var isReadOnly: Bool { channel.isReadOnly }
    public var channelOwner: String? { channel.channelOwner }
    /// Joined and invited, as Matrix and the size cap count them.
    public var channelMembers: Int { channel.channelMembers }
    public var channelInvited: Int { channel.channelInvited }
    /// People who accepted, not counting the owner.
    public var channelFollowers: Int { ChannelCounts.followers(members: channelMembers, invited: channelInvited) }

    /// Takes back a pending invite. True once it's gone.
    public func cancelInvite(_ person: String) async -> Bool {
        do {
            notice = nil
            try await channel.cancelInvite(person)
            return true
        } catch {
            notice = MessagesModel.describe(error)
            return false
        }
    }
    public private(set) var sendingVideo = false
    /// Draws and opens shared posts in this chat. Set by `MessagesModel.open`.
    @ObservationIgnored public var sharedContent: SharedContentHooks?
    private let channel: any ChatChannel
    private var typingSent = false
    private let defaults: UserDefaults

    init(channel: any ChatChannel, ownUserID: String? = nil, defaults: UserDefaults = .standard, threadRoot: String? = nil,
         delivery: ComposerDelivery? = nil) {
        let storage = channel.composerStore?.scoped(room: channel.id, thread: threadRoot)
        draftStore = storage
        self.delivery = delivery ?? ComposerDelivery(store: storage)
        self.threadRoot = threadRoot
        self.channel = channel
        self.ownUserID = ownUserID
        self.title = channel.title
        self.groupPhotoLocation = channel.photo
        self.isManaged = channel.isManaged
        self.defaults = defaults
        do {
            if let bytes = try storage?.read("text") { draft = String(decoding: bytes, as: UTF8.self) }
        } catch { notice = "Couldn’t reopen the message draft." }
    }

    private var share: Bool { MessagesPreferences.shareReadAndTyping(defaults, user: ownUserID) }
    private var sharesTyping: Bool { MessagesPreferences.shareTyping(defaults, user: ownUserID) }
    /// Under a day left, or read and waiting to go.
    func goesSoon(_ message: ChatMessage, now: Date = Date()) -> Bool {
        guard let lifetime = disappearingState.setting.lifetime else { return message.seen }
        return message.time.addingTimeInterval(lifetime).timeIntervalSince(now) < min(86_400, lifetime / 2)
    }
    /// Whether the other person's receipts show: only while yours go to them.
    var showsReceipts: Bool { share }

    /// False while the chat only shows on the home tile. Seeing it there isn't reading it, so nothing
    /// is marked read and no receipt goes until the person opens the chat.
    private var marksRead = true
    private var chatOpenedAt = Date()

    public func start(markingRead: Bool = true) async {
        guard !chatClosed, !Task.isCancelled else { return }
        marksRead = markingRead
        chatOpenedAt = Date()
        if threadRoot == nil { viewedUpTo = ViewedMark.read(room: channel.id, user: ownUserID, defaults) }
        await channel.observeDisappearing { [weak self] setting in
            Task { @MainActor in
                guard let self, !self.chatClosed else { return }
                self.disappearingState = setting
                await self.removeDue()
            }
        }
        guard !chatClosed, !Task.isCancelled else { return }
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                self.now = Date()
                await self.removeDue()
            }
        }
        await channel.observe(
            messages: { [weak self] messages in
                Task { @MainActor in
                    guard let self, !self.chatClosed else { return }
                    for (id, override) in self.savedHere {
                        if let remote = messages.first(where: { $0.id == id }), remote.savedBy == override {
                            self.savedHere.removeValue(forKey: id)
                        }
                    }
                    self.delivery.reconcile(messages)
                    let lostHistory = Self.lostHistory(from: self.all, to: messages)
                    self.all = messages
                    self.now = Date()
                    if lostHistory { self.reloadHistory() }
                    if !self.reloadingHistory { self.loaded = true }
                    // Every time, not only for a new message: a hidden note counts as unread until it's read too,
                    // and the library sends nothing when there's nothing newer to mark.
                    if self.marksRead { await self.channel.markRead(share: self.share) }
                    await self.removeDue()
                }
            },
            typing: { [weak self] names in
                Task { @MainActor in
                    guard let self, !self.chatClosed else { return }
                    self.typing = self.sharesTyping ? names.map(MessagesUsername.display) : []
                }
            }
        )
        guard !chatClosed, !Task.isCancelled else { return }
        await channel.loadEarlier()
        guard !chatClosed, !Task.isCancelled else { return }
        if threadRoot == nil {
            channel.observePins { [weak self] in
                Task { @MainActor in self?.reloadPins() }
            }
            reloadPins()
        }
        loaded = true
        if marksRead {
            outbox?.clearUnreadMark(chatID)
            await channel.markRead(share: share)
        }
    }

    @ObservationIgnored private var reloadingHistory = false

    /// The server can hand the timeline over again from its newest end while a chat is open. What was on the
    /// screen before that has to be asked for again, or the chat looks empty.
    nonisolated static func lostHistory(from old: [ChatMessage], to new: [ChatMessage]) -> Bool {
        guard let first = old.first(where: { $0.matrixEventID != nil }), new.count < old.count else { return false }
        return !new.contains { $0.matrixEventID == first.matrixEventID }
    }

    private func reloadHistory() {
        guard !reloadingHistory else { return }
        reloadingHistory = true
        if all.isEmpty { loaded = false }
        Task {
            await channel.loadEarlier()
            reloadingHistory = false
            loaded = true
        }
    }

    func seek(_ event: String) async throws {
        while !chatClosed && !Task.isCancelled {
            if messages.contains(where: { $0.matrixEventID == event && $0.kind != .deleted }) { return }
            let reachedStart = try await channel.searchEarlier()
            try await Task.sleep(for: .milliseconds(150))
            if reachedStart { return }
        }
    }

    public func loadEarlier() async {
        guard !chatClosed, !Task.isCancelled else { return }
        await channel.loadEarlier()
    }

    func appointmentMessage(_ id: String) async -> AppointmentMessageLookup {
        // Older appointments kept a local timeline ID. Upgrade the lookup when that item is still loaded.
        let local = all.first { $0.id == id }
        guard let eventID = id.hasPrefix("$") ? id : local?.matrixEventID else {
            return local?.kind == .deleted ? .deleted : .unavailable
        }
        let result = await channel.appointmentMessage(eventID: eventID)
        guard !Task.isCancelled else { return .unavailable }
        if case .available(let message) = result, !canShowAppointmentMessage(message) { return .unavailable }
        return result
    }

    func canShowAppointmentMessage(_ message: ChatMessage) -> Bool {
        let live = all.first { $0.matrixEventID == message.matrixEventID }
        return live?.kind != .deleted && message.appointmentText != nil
            && !DisappearingRule.visible([message], state: disappearingState, now: now, viewedUpTo: viewedUpTo).isEmpty
    }

    /// Redacts your own messages when their disappearing or open-once rule is due.
    func removeDue() async {
        guard threadRoot == nil, !chatClosed else { return }
        if let event = editingEvent, !messages.contains(where: { $0.matrixEventID == event && canEdit($0) }) {
            cancelEdit()
        }
        if let reply = replyingTo {
            replyingTo = messages.first { $0.id == reply.id && $0.kind != .deleted }
        }
        let due = DisappearingRule.due(
            all, state: disappearingState, now: now, isGroup: channel.isGroup, ownUserID: ownUserID
        )
        let visible = Set(DisappearingRule.visible(all, state: disappearingState, now: now,
                                                  viewedUpTo: viewedUpTo).map(\.id))
        var queued = Set<String>()
        all.removeAll { message in
            guard message.kind == .text, !visible.contains(message.id) else { return false }
            if let event = message.matrixEventID, channel.discardExpiredText(event, own: message.isOwn) {
                queued.insert(message.id)
                return true
            }
            return !message.isOwn
        }
        for message in due where !queued.contains(message.id) && !removing.contains(message.id) {
            if message.viewOnce {
                guard marksRead, let latest = all.first(where: { $0.id == message.id }),
                      latest.savedBy == nil, !latest.onceGone, latest.kind != .deleted else { continue }
                if !channel.isGroup, !latest.onceRemovedFromChat,
                   now.timeIntervalSince(latest.time) < ViewOnce.expiryInterval {
                    // A replay that starts while this chat is open can still be saved during viewing.
                    let senderID = ownUserID ?? latest.sender
                    guard latest.replayedBy.contains(where: { $0.key != senderID && $0.value <= chatOpenedAt }) else {
                        continue
                    }
                }
            }
            removing.insert(message.id)
            do {
                try await channel.delete(message.id)
                if message.kind == .text { all.removeAll { $0.id == message.id } }
            } catch {
                removing.remove(message.id)
            }
        }
    }

    /// Renames a group. Nil or empty takes the name away, and it's shown by its members again.
    public func rename(_ typed: String) async -> Bool {
        guard !isManaged else { return false }
        do {
            notice = nil
            let name = GroupName.clean(typed)
            try await channel.rename(name)
            if let name { title = name }
            return true
        } catch {
            notice = MessagesModel.describe(error)
            return false
        }
    }

    /// Sets or removes a group's photo. It's redrawn on this device first, so no camera details go with it.
    public func setGroupPhoto(_ original: Data?) async -> Bool {
        do {
            notice = nil
            let prepared = try original.map { try GroupPhoto.prepare($0) }
            try await channel.setPhoto(prepared)
            return true
        } catch {
            notice = MessagesModel.describe(error)
            return false
        }
    }

    /// Everyone in the room with their levels, for the info screen. Empty with `notice` when it can't be read.
    public func loadMembers() async -> [ChatMember] {
        do {
            return try await channel.members()
        } catch {
            notice = MessagesModel.describe(error)
            return []
        }
    }

    /// Makes someone an admin or not. True once the room has it.
    public func setAdmin(_ person: String, to isAdmin: Bool) async -> Bool {
        do {
            notice = nil
            try await channel.setAdmin(person, to: isAdmin)
            return true
        } catch {
            notice = MessagesModel.describe(error)
            return false
        }
    }

    /// Reports this chat to Totality's server admins. True once it's sent.
    public func report(_ reason: String) async -> Bool {
        do {
            notice = nil
            try await channel.report(reason)
            return true
        } catch {
            notice = MessagesModel.describe(error)
            return false
        }
    }

    public func setDisappearing(_ setting: Disappearing) async {
        guard !isManaged else { return }
        do {
            notice = nil
            try await channel.setDisappearing(setting)
            // The server's own copy follows through the subscription, with its exact start time.
            if disappearingState.setting != setting {
                disappearingState = DisappearingState(setting: setting, since: Date(), changedBy: nil)
            }
        } catch {
            notice = MessagesModel.describe(error)
        }
    }

    /// Prepares a short video off the main thread, then queues it.
    public func sendVideo(
        _ original: URL,
        viewOnce: Bool = false,
        seconds: Int = ViewOnce.defaultDurationSeconds,
        caption: String? = nil
    ) async {
        guard !sendingVideo else { return }
        if viewOnce && channel.channelAccess != nil {
            try? FileManager.default.removeItem(at: original)
            notice = "Photos that open once can't be sent to broadcast channels."
            return
        }
        sendingVideo = true
        defer {
            sendingVideo = false
            try? FileManager.default.removeItem(at: original)
        }
        let reply = replyingTo
        replyingTo = nil
        // Making it smaller is the long part, and it goes on with the chat left. No pause: it can't be held.
        var line = ProgressJob(module: .messages, name: "1 video", icon: "video",
                               destination: delivery.destination.map { "To \($0.title)" } ?? "To a chat",
                               step: "Getting it ready")
        line.opens = false
        let job = delivery.jobs.start(line)
        defer { delivery.jobs.end(job) }
        do {
            notice = nil
            var video = try await (viewOnce ? VideoPrep.prepareOnce(original) : VideoPrep.prepare(original))
            video.viewOnce = viewOnce
            video.onceSeconds = seconds
            let cleanCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
            video.caption = (cleanCaption?.isEmpty == false) ? cleanCaption : nil
            defer { try? FileManager.default.removeItem(at: video.file) }
            try await channel.sendVideo(video, replyingTo: reply?.id)
        } catch {
            replyingTo = reply
            notice = MessagesModel.describe(error)
        }
    }

    /// A video opened on this device, written briefly where the player can read it. The caller
    /// removes the file when the player closes.
    public func playableVideo(_ message: ChatMessage) async -> URL? {
        guard !message.viewOnce || message.isSavedOnce else { return nil }
        guard let data = try? await channel.video(message.id) else { return nil }
        return try? VideoFiles.playable(data)
    }

    func downloadVoice(_ message: ChatMessage) async -> Data? {
        guard !chatClosed, let bytes = await downloadFile(message),
              !chatClosed, !Task.isCancelled,
              messages.contains(where: {
                  $0.id == message.id && $0.matrixEventID == message.matrixEventID &&
                  $0.attachmentName == message.attachmentName && $0.decrypted && $0.kind != .deleted
              }) else { return nil }
        return bytes
    }

    func downloadFile(_ message: ChatMessage) async -> Data? {
        guard message.attachmentName != nil, message.decrypted, message.state == .sent else { return nil }
        do {
            let data = try await channel.downloadFile(message.id)
            FilePages.note(data, id: message.id)
            return data
        }
        catch { notice = MessagesModel.describe(error); return nil }
    }

    public enum CardDelivery: Sendable { case sent, failed, unknown }

    /// Sends a share card (a shared doc or list's link) in this chat. `unknown` when it may have gone.
    @discardableResult
    public func sendShareCard(_ text: String) async -> CardDelivery {
        do {
            try await channel.sendSharedText(text)
            return .sent
        } catch MessagesError.deliveryUnknown {
            notice = MessagesModel.describe(MessagesError.deliveryUnknown)
            return .unknown
        } catch {
            notice = MessagesModel.describe(error)
            return .failed
        }
    }

    /// The Totality usernames of everyone who has joined this chat, other than you. Invited people who
    /// haven't joined, and people on other servers, aren't in it. Nil if the members can't be read.
    public func joinedUsernames() async -> [String]? {
        // Read fresh, in a direct chat too: someone who left mustn't be given a note.
        guard let members = try? await channel.members() else { return nil }
        return members.filter { !$0.invited && $0.id != ownUserID }.compactMap { MessagesPeople.handle(of: $0.id) }
    }

    /// Sends the draft, through `prepare` (which turns picked mentions into links). If it fails, the
    /// draft comes back as it was typed. Says whether it was sent.
    @discardableResult
    public func send(prepare: (String) -> String = { $0 }) async -> Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        // The server refuses it too. This just says so before the message is queued.
        if let access = channel.channelAccess, !access.canPost {
            notice = ChannelLabels.followerNote
            return false
        }
        guard !channel.isReadOnly else {
            notice = ChannelLabels.readOnly
            return false
        }
        guard !sendingText, !chatClosed,
              ChannelCommand.parse(draft) == nil,
              ComposerSlashCommand.parse(draft) == nil else { return false }
        sendingText = true
        defer { sendingText = false }
        let original = draft
        let reply = replyingTo
        do {
            notice = nil
            if needsKeys {
                guard await settleBeforeRetry(), !chatClosed, draft == original, !Task.isCancelled else { return false }
            }
            let prepared = prepare(text)
            guard ChannelCommand.parse(prepared) == nil,
                  ComposerSlashCommand.parse(prepared) == nil else { return false }
            if let outbox, !outbox.isOnline {
                guard outbox.generation == connectionGeneration else { throw MessagesError.notSignedIn }
                try outbox.savePosts(outbox.localPosts + [LocalPost(room: chatID, thread: threadRoot, title: title,
                                                                    text: prepared, draft: original, reply: reply.map { $0.eventID ?? $0.id })])
            } else {
                try await channel.send(prepared, replyingTo: reply?.id)
            }
            if draft == original { draft = "" }
            if replyingTo?.id == reply?.id { replyingTo = nil }
            await draftChanged()
            Haptics.play(.send)
            return true
        } catch {
            if draft == original {
                needsKeys = error as? MessagesError == .missingKeys
                sendFailure = MessagesModel.describe(error)
            }
            notice = MessagesModel.describe(error)
            return false
        }
    }

    /// Prepares a photo off the main thread, then queues it. It's sealed by the SDK before upload.
    public func sendPhoto(
        _ original: Data,
        viewOnce: Bool = false,
        seconds: Int = ViewOnce.defaultDurationSeconds,
        caption: String? = nil
    ) async {
        guard !sendingPhoto else { return }
        if viewOnce && channel.channelAccess != nil {
            notice = "Photos that open once can't be sent to broadcast channels."
            return
        }
        sendingPhoto = true
        defer { sendingPhoto = false }
        let reply = replyingTo
        replyingTo = nil
        do {
            notice = nil
            var photo = try await Task.detached(priority: .userInitiated) { try PhotoPrep.prepare(original) }.value
            photo.viewOnce = viewOnce
            photo.onceSeconds = seconds
            let cleanCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
            photo.caption = (cleanCaption?.isEmpty == false) ? cleanCaption : nil
            photo.disappearingAtSend = disappearing != .off
            try await channel.sendPhoto(photo, replyingTo: reply?.id)
        } catch {
            replyingTo = reply
            notice = MessagesModel.describe(error)
        }
    }

    var latestReactablePost: ChatMessage? {
        guard channelAccess?.canReact == true else { return nil }
        return messages.last { ChatScroll.canHeart($0) }
    }

    public func toggleReaction(_ key: String, on message: ChatMessage) async {
        guard channelAccess?.canReact != false else { notice = "Reactions are off in this channel."; return }
        do {
            notice = nil
            try await channel.toggleReaction(key, on: message.id)
        } catch {
            notice = MessagesModel.describe(error)
        }
    }

    /// Only ever called after the person confirmed it.
    public func delete(_ message: ChatMessage) async {
        guard message.canDelete else { return }
        do {
            notice = nil
            if replyingTo?.id == message.id { replyingTo = nil }
            try await channel.delete(message.id)
            if message.kind == .text { all.removeAll { $0.id == message.id && $0.kind == .text } }
        } catch {
            notice = MessagesModel.describe(error)
        }
    }

    func cachedStill(_ message: ChatMessage) -> CGImage? {
        guard !chatClosed, !message.viewOnce || message.isSavedOnce else { return nil }
        return photos.pictures[message.id + "|true"]
    }

    func still(_ message: ChatMessage) async -> CGImage? {
        guard !chatClosed, let data = await photo(message, thumbnail: true), !chatClosed else { return nil }
        return await photos.decode(data, key: message.id + "|true")
    }

    /// A photo opened on this device, kept in memory while the chat is open (unless open-once & unsaved).
    public func photo(_ message: ChatMessage, thumbnail: Bool) async -> Data? {
        guard !message.viewOnce || message.isSavedOnce else { return nil }
        let key = "\(message.id)|\(thumbnail)"
        if let cached = photos[key] { return cached }
        if message.isVideo && message.isSavedOnce,
           let videoData = try? await channel.video(message.id),
           let frame = await VideoFiles.thumbnail(fromVideoData: videoData) {
            photos[key] = frame
            return frame
        }
        guard let data = try? await channel.photo(message.id, thumbnail: thumbnail) else { return nil }
        photos[key] = data
        return data
    }

    func canSavePhotoCopy(_ message: ChatMessage) -> Bool {
        guard !chatClosed, let event = message.eventID, message.allowsPhotoCopy(in: disappearingState),
              let current = all.first(where: { $0.id == message.id }), current.eventID == event else { return false }
        return current.allowsPhotoCopy(in: disappearingState) && channel.photoCopyIsCurrent(message.id, event: event)
    }

    /// A photo for the share sheet, under the same rules as a saved copy: the server is asked that it's still
    /// there and that you're still in the chat.
    func photoToShare(_ message: ChatMessage) async -> Data? {
        guard let event = message.eventID, canSavePhotoCopy(message) else { return nil }
        do {
            let data = try await channel.photoForLibraryCopy(message.id)
            try await channel.validatePhotoCopy(message.id, event: event)
            guard canSavePhotoCopy(message) else { throw PhotoCopyError.unavailable }
            return data
        } catch {
            notice = "This photo couldn’t be shared. Try again."
            return nil
        }
    }

    func savePhotoCopy(_ message: ChatMessage, using saver: any PhotoCopySaver, report: Bool = false) async {
        guard let event = message.eventID, canSavePhotoCopy(message),
              photoCopyStates[message.id] != .saving, photoCopyStates[message.id] != .saved else { return }
        photoCopyStates[message.id] = .saving
        do {
            let data = try await channel.photoForLibraryCopy(message.id)
            try Task.checkCancellation()
            guard canSavePhotoCopy(message) else { throw PhotoCopyError.unavailable }
            try await saver.savePhotoCopy(data, from: .message(room: chatID, event: event), access: PhotoCopyAccess(
                recheck: { try await self.channel.validatePhotoCopy(message.id, event: event) },
                isCurrent: { self.canSavePhotoCopy(message) }
            ))
            guard canSavePhotoCopy(message) else { throw PhotoCopyError.unavailable }
            photoCopyStates[message.id] = .saved
            if report { notice = "Saved to Totality Photos" }
        } catch {
            photoCopyStates[message.id] = .failed
            if report { notice = "This photo couldn’t be saved. Try again." }
        }
    }

    /// What to say under a message about it disappearing, if it will.
    public func marker(for message: ChatMessage) -> String? {
        DisappearingRule.marker(for: message, state: disappearingState, now: now)
    }

    public func receiverStatus(for message: ChatMessage) -> OnceRule.ReceiverStatus {
        OnceRule.receiverStatus(
            for: message,
            ownUserID: ownUserID,
            localOpenCount: openedCountsHere[message.id] ?? 0,
            now: now
        )
    }

    public func senderStatus(for message: ChatMessage) -> OnceRule.SenderStatus {
        OnceRule.senderStatus(for: message, ownUserID: ownUserID, now: now)
    }

    /// Opens an open-once photo or video for its initial view or its one allowed replay.
    /// Status is recorded first via encrypted `OnceEvent`, so a bad connection does not burn it.
    public func openOnce(_ message: ChatMessage, now currentNow: Date? = nil) async -> OnceOpenedMedia? {
        let evalNow = currentNow ?? now
        let localCount = openedCountsHere[message.id] ?? 0
        if OnceRule.isExpired(message, now: evalNow) {
            notice = "That \(message.isVideo ? "video" : "photo") expired before it was opened."
            return nil
        }
        guard OnceRule.canOpen(message, ownUserID: ownUserID, localOpenCount: localCount, now: evalNow) else {
            return nil
        }
        let mediaKind: ViewOnce.MediaKind = message.isVideo ? .video : .photo
        let loadedMedia: OnceOpenedMedia
        if message.isVideo {
            guard let data = try? await channel.video(message.id), let url = try? VideoFiles.playable(data) else {
                notice = "That video didn't open, and it hasn't been used up. Check your connection and try again."
                return nil
            }
            loadedMedia = .video(url)
        } else {
            guard let data = try? await channel.photo(message.id, thumbnail: false) else {
                notice = "That photo didn't open, and it hasn't been used up. Check your connection and try again."
                return nil
            }
            loadedMedia = .photo(data)
        }
        let nextKind = OnceRule.nextOpenKind(for: message, ownUserID: ownUserID, localOpenCount: localCount)
        do {
            notice = nil
            try await channel.sendOnceEvent(OnceEvent(
                targetID: message.id,
                kind: nextKind,
                media: mediaKind,
                mediaSender: message.sender
            ))
        } catch {
            if case .video(let url) = loadedMedia { VideoFiles.remove(url) }
            notice = "It couldn't be marked opened, so it stays closed for now. \(MessagesModel.describe(error))"
            return nil
        }
        openedCountsHere[message.id] = max(localCount + 1, nextKind == .replayed ? 2 : 1)
        photos.removeAll()
        return loadedMedia
    }

    /// Cleans up temporary decrypted files/cache once the viewer dismisses an open-once photo/video.
    public func finishOnceViewing(_ message: ChatMessage, videoURL: URL?) {
        if let videoURL { VideoFiles.remove(videoURL) }
        if !message.isSavedOnce {
            photos.remove("\(message.id)|false")
            photos.remove("\(message.id)|true")
        }
    }

    /// Tells the sender (encrypted inside the room) when the viewer took a screenshot.
    public func markScreenshot(on message: ChatMessage) async {
        guard message.viewOnce else { return }
        let mediaKind: ViewOnce.MediaKind = message.isVideo ? .video : .photo
        try? await channel.sendOnceEvent(OnceEvent(
            targetID: message.id,
            kind: .screenshot,
            media: mediaKind,
            mediaSender: message.sender
        ))
    }

    /// Saves an open-once photo/video in the chat (both sides see who saved it; stays E2EE).
    @discardableResult
    public func saveOnce(_ message: ChatMessage) async -> Bool {
        guard message.viewOnce, message.state == .sent, message.decrypted, !message.onceGone,
              all.first(where: { $0.id == message.id })?.onceGone != true else { return false }
        let mediaKind: ViewOnce.MediaKind = message.isVideo ? .video : .photo
        let previous = savedHere[message.id]
        let optimistic = ownUserID ?? "you"
        savedHere[message.id] = optimistic
        do {
            notice = nil
            try await channel.sendOnceEvent(OnceEvent(
                targetID: message.id,
                kind: .saved,
                media: mediaKind,
                mediaSender: message.sender
            ))
            if all.first(where: { $0.id == message.id })?.savedBy == optimistic {
                savedHere.removeValue(forKey: message.id)
            }
            return true
        } catch {
            if let previous { savedHere[message.id] = previous } else { savedHere.removeValue(forKey: message.id) }
            notice = MessagesModel.describe(error)
            return false
        }
    }

    /// Removes a previously saved open-once item from the chat for both people.
    @discardableResult
    public func unsaveOnce(_ message: ChatMessage) async -> Bool {
        guard message.viewOnce, message.isSavedOnce else { return false }
        let mediaKind: ViewOnce.MediaKind = message.isVideo ? .video : .photo
        let previous = savedHere[message.id]
        savedHere[message.id] = .some(nil)
        do {
            notice = nil
            try await channel.sendOnceEvent(OnceEvent(
                targetID: message.id,
                kind: .unsaved,
                media: mediaKind,
                mediaSender: message.sender
            ))
            if all.first(where: { $0.id == message.id })?.savedBy == nil {
                savedHere.removeValue(forKey: message.id)
            }
            openedCountsHere[message.id] = max(openedCountsHere[message.id] ?? 0, 2)
            photos.remove("\(message.id)|false")
            photos.remove("\(message.id)|true")
            return true
        } catch {
            if let previous { savedHere[message.id] = previous } else { savedHere.removeValue(forKey: message.id) }
            notice = MessagesModel.describe(error)
            return false
        }
    }

    public func retry(_ message: ChatMessage) async {
        do {
            notice = nil
            if message.encryptionFailed {
                guard await settleBeforeRetry(), !chatClosed, !Task.isCancelled else { return }
            }
            try await channel.retry(message.id)
        } catch {
            notice = MessagesModel.describe(error)
        }
    }

    /// Tells the other person you're typing, only while the switch allows it and only on a change.
    public func draftChanged() async {
        let typingNow = sharesTyping && !draft.isEmpty
        guard typingNow != typingSent else { return }
        typingSent = typingNow
        await channel.setTyping(typingNow)
    }

    public func close() {
        guard !chatClosed else { return }
        timelineChanged = nil
        onClosing?()
        onClosing = nil
        // A file on its way finishes without the chat on screen. Signing out stops it.
        let sending = outbox != nil && delivery.active != nil
        if !sending { delivery.cancel() }
        pinTask?.cancel()
        chatClosed = true
        clock?.cancel()
        clock = nil
        // After viewing: what you've seen now won't show next time you open the chat. A look on the
        // home tile isn't a viewing.
        if threadRoot == nil, marksRead, disappearing == .afterViewing, let newest = all.filter({ !$0.isOwn && disappearingState.covers($0) }).map(\.time).max() {
            ViewedMark.save(newest, room: channel.id, user: ownUserID, defaults)
            viewedUpTo = newest
            for message in all where !message.isOwn && message.kind == .text && disappearingState.covers(message) {
                if let event = message.matrixEventID { _ = channel.discardExpiredText(event, own: false) }
            }
            all.removeAll { !$0.isOwn && $0.kind == .text && disappearingState.covers($0) }
        }
        photos.removeAll()
        let wasTyping = typingSent
        typingSent = false
        if sending {
            Task { [channel, delivery] in
                await delivery.settled()
                channel.close()
            }
        } else {
            channel.close()
        }
        if wasTyping { Task { [channel] in await channel.setTyping(false) } }
    }
}
