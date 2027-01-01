import Foundation
import Observation
import TotalityCore

/// Your groups, read from their encrypted rooms on this device.
@MainActor
@Observable
public final class GroupsModel {
    public enum Phase: Equatable { case loading, ready, unavailable(String) }

    public private(set) var alertRevision = 0
    public internal(set) var phase: Phase = .loading
    public internal(set) var groups: [Group] = [] {
        didSet {
            if !groups.elementsEqual(oldValue, by: {
                $0.room == $1.room && $0.channels == $1.channels && $0.docs == $1.docs
            }) { alertRevision += 1 }
        }
    }
    public internal(set) var invites: [SharedRoomInvite] = [] {
        didSet { if invites != oldValue { alertRevision += 1 } }
    }
    /// Invitations to a real Totality group, from someone the server names. Only these can be accepted.
    public internal(set) var confirmedInvites: Set<SharedRoomInvite> = []
    /// The role an invitation gives, when the server says. It leaves the role out of invitations, so this is
    /// usually empty until you've joined.
    public private(set) var inviteRoles: [SharedRoomInvite: GroupRole] = [:]
    public internal(set) var verifiedLinkInvites: [SharedRoomInvite: PersistedJoinRequest] = [:]
    public var incomingInviteURL: URL?
    /// The invitation from a link opened just now, shown on Home.
    public internal(set) var openedLink: OpenedInviteLink?
    /// A group this person just joined, for Home to open once it's listed.
    var groupToOpen: String?
    @ObservationIgnored private var joinedHere: Set<String> = []
    @ObservationIgnored private var triedToJoin: Set<SharedRoomInvite> = []
    /// The Reader, for adding what's in it to a group's Docs.
    @ObservationIgnored public var readerAttachments: (any ReaderAttachmentSource)?
    /// Where group docs' files came from, on this person's side only.
    @ObservationIgnored public var origins: (any GroupOriginKeeping)?
    /// What's on its way from the Reader, by group, so a failed one can be made again.
    /// What was last added from the Reader to each group, and whether it's there yet.
    struct ReaderAdd: Equatable { let id: UUID; let item: UUID; var isDone: Bool }
    var readerAdds: [String: ReaderAdd] = [:]
    @ObservationIgnored var readerUploads: [String: (item: ReaderAttachment, source: any ReaderAttachmentSource)] = [:]
    public internal(set) var activeInviteLinks: [String: [StoredCreatedInviteLink]] = [:]
    public internal(set) var pendingJoinRequests: [PersistedJoinRequest] = []
    public internal(set) var processingInviteLinks = false
    /// Links other admins sent this phone. Never saved.
    var sharedInviteLinks: [String: [StoredCreatedInviteLink]] = [:]
    var syncingLinkKeys: Set<String> = []
    var madeLinksRooms: [String: String] = [:]
    /// People this phone invited by link who aren't Members yet.
    public internal(set) var linkInvitees: [LinkInvitee] = []
    public private(set) var joining: SharedRoomInvite?
    private(set) var failedDecline: SharedRoomInvite?
    public private(set) var failedJoins: Set<SharedRoomInvite> = []
    // A successful Matrix join can precede the keys for the group or its channels.
    // Retrying that step only refreshes history. Never join or decline the room twice.
    private var partialJoins: [String: (invite: SharedRoomInvite, role: GroupRole?, link: PersistedJoinRequest?)] = [:]
    /// Groups you have joined whose channels haven't all arrived.
    public var pendingChannels: Set<SharedRoomInvite> { Set(partialJoins.values.map { $0.invite }) }
    /// Joined by a link, with channels an admin's phone still has to add.
    public func waitsForAdmin(_ invite: SharedRoomInvite) -> Bool {
        guard verifiedLinkInvites[invite] != nil, pendingChannels.contains(invite) else { return false }
        guard let group = group(invite.room) else { return true }
        return group.channels.contains { channel in
            guard channel.kind != .adminWiki, opens(channel, in: group) else { return false }
            let membership = rooms.membership(in: channel.room)
            return membership == nil || membership == .left
        }
    }
    private var pendingOpen: (group: String, channel: String)?
    private(set) var refreshing = false

    enum ChannelState { case loading, failed, ready }

    func channelState(in group: Group) -> ChannelState {
        let missing = ownRole(in: group) != .guest && group.channels.contains {
            $0.kind == .text && opens($0, in: group) && !verified.contains(Self.pair(group.room, $0))
        }
        if isSaved(group) { return .ready }
        if phase == .loading { return .loading }
        if stale.contains(group.room) || missing || group.listingIncomplete { return refreshing ? .loading : .failed }
        return .ready
    }

    /// Channels you're in whose own history names their group, as "group channel" pairs. A room listed by
    /// one group never counts for another, and nothing here changes a room that isn't in this set.
    var verified: Set<String> = [] {
        didSet { if verified != oldValue { alertRevision += 1 } }
    }
    /// Groups whose latest history didn't load, so what's shown may be out of date.
    var stale: Set<String> = []
    /// Listed rooms whose history, fully read, binds them to some other group or none. Not this group's.
    var mismatched: Set<String> = []
    /// True when some group or channel didn't load, so Home can offer to try again.
    public private(set) var isIncomplete = false
    /// Rooms whose membership was confirmed as joined, but whose history failed to load this refresh.
    public private(set) var unresolvedRooms: Set<String> = []
    var makingGroup = false
    public func openNewGroupSheet() { makingGroup = true }
    var showingHidden = false
    var homeOrder: [String]
    var hiddenRooms: Set<String>
    let homeKey: String?
    // A refresh can observe several increases at once. Keep ties instead of guessing their order.
    private(set) var lastIncrease: [String: Int] = [:]
    public internal(set) var unread: [String: Int] = [:]
    public private(set) var ownUsername: String?
    #if DEBUG
    /// The Docs list is made up for a screenshot, so nothing reads over it.
    @ObservationIgnored var debugDocs = false
    @ObservationIgnored var debugDocsPage: String?
    /// The made-up database behind "Garden plan", given by the app since Groups can't build one.
    @ObservationIgnored public var debugDatabaseHistory: SharedRoomHistory?
    @ObservationIgnored var debugDatabasePage: String?
    @ObservationIgnored public var debugListHistory: SharedRoomHistory?
    @ObservationIgnored var debugDocHistory: SharedRoomHistory?
    @ObservationIgnored var debugDocState = ""
    func debugSignIn(as username: String) { ownUsername = username }
    #endif
    /// The notice to show. A made-up screen has no rooms to connect to, so it shows none.
    var shownNotice: String? {
        #if DEBUG
        if debugDocs { return nil }
        #endif
        return notice
    }
    /// How far a deletion has got, 0 to 1, while one runs.
    public internal(set) var deletionProgress: Double?
    /// Rooms a deletion that stopped part way couldn't empty, by group.
    public internal(set) var unfinishedGroupDeletions: [String: [String]] = [:]
    /// People whose removal didn't finish, by group, with the channels they're still in.
    public internal(set) var unfinishedRemovals: [String: [String: [String]]] = [:]
    /// People whose role change didn't reach every channel, by group, with those channels.
    public internal(set) var unfinishedRoles: [String: [String: [String]]] = [:]
    /// How far a change to a group's custom roles has got, by group.
    public internal(set) var roleWork: [String: GroupRoleWork] = [:]
    /// Set by the app: finish custom role changes after each load.
    @ObservationIgnored public var settlesRoles = false
    @ObservationIgnored var settlingRoles = false
    @ObservationIgnored var settledRoles: [String: Int] = [:]
    @ObservationIgnored var announcedRoles: Set<String> = []
    @ObservationIgnored var triedRoleInvites: [String: Date] = [:]
    /// Key changes and copies still to be sent after a role change, by group. Kept, so closing the app loses none.
    @ObservationIgnored var owedRoleSteps: [String: [String]] = [:] {
        didSet {
            if let homeKey { (defaults ?? .standard).set(owedRoleSteps, forKey: homeKey + ".roleSteps") }
        }
    }
    /// Set by the app: carry on with handing groups over after each load.
    @ObservationIgnored public var movesGroups = false
    /// The groups' public pages, for articles. Nil when this build has no server.
    @ObservationIgnored public var groupPages: (any GroupPageService)?
    /// Set by the app: keep the pages in step with their groups after each load.
    @ObservationIgnored public var settlesPages = false
    /// Someone's first name as this phone shows it, for saying who can turn a group's articles on.
    @ObservationIgnored public var shownFirstName: ((String) -> String?)?
    @ObservationIgnored var settlingPages = false
    /// What each group's page was last brought in line with, by the group's room, and when, so a load every minute
    /// doesn't ask the server each time.
    @ObservationIgnored var settledPages: [String: (seen: Int, at: Date)] = [:]
    /// Whom this phone has told about each group's page, by the group's room, until its history shows it.
    @ObservationIgnored var toldOfPage: [String: (ref: GroupPageRef, people: Set<String>)] = [:]
    var articlePages: [String: GroupArticles] = [:]
    @ObservationIgnored var movingGroups = false
    /// How far this phone has got with a move, by the old group's room.
    var handoverWork: [String: GroupHandoverWork] = [:]
    /// People the new owner can't invite, by the old group's room.
    @ObservationIgnored var leftBehind: [String: Set<String>] = [:]
    /// Offers whose new owner this phone, the old owner's, has let into everything.
    @ObservationIgnored var helpedHeirs: Set<UUID> = []
    /// What a new owner had before this phone began letting them in, by group and offer, until it's done and the move was
    /// still wanted afterwards. Written down first and kept, so it goes back even if another of the owner's phones called
    /// the move off and gave everything back while a change from here was still on its way.
    @ObservationIgnored var lending: [String: [UUID: GroupHandover.Lent]] = [:] {
        didSet {
            if let homeKey { (defaults ?? .standard).set(try? JSONEncoder().encode(lending), forKey: homeKey + ".lending") }
        }
    }
    /// Handovers this phone asked the other admins' apps about.
    @ObservationIgnored var askedForHandover: Set<UUID> = []
    /// What this phone posted into each new room it's copying to, as digests, written down before it's sent. Only
    /// that is ever cleared to copy again.
    @ObservationIgnored var handoverCopies: [String: [String]] = [:] {
        didSet {
            if let homeKey { (defaults ?? .standard).set(handoverCopies, forKey: homeKey + ".handoverCopies") }
        }
    }
    /// For which offer and until when this device may move each group. By the old group's room.
    @ObservationIgnored var turns: [String: HandoverTurn] = [:]
    /// Comments as they stand in rooms from before a handover, by room and event.
    @ObservationIgnored var earlierComments: [String: [String: GroupDocComment]] = [:]
    /// Groups followed to their new rooms, by the new group's room. Kept, so closing the app loses nothing.
    var follows: [String: GroupFollow] = [:] {
        didSet {
            if follows != oldValue { alertRevision += 1 }
            if let homeKey { (defaults ?? .standard).set(try? JSONEncoder().encode(follows), forKey: homeKey + ".follows") }
        }
    }
    /// How long other phones get to notice that changes should wait.
    @ObservationIgnored var copyDelay = Duration.seconds(3)
    @ObservationIgnored var handoverRetry: Task<Void, Never>?
    /// A group now lives in new rooms: its old room, then its new one.
    @ObservationIgnored public var groupMoved: ((String, String) -> Void)?
    public var notice: String?
    /// Whether the invitations waiting for an answer are on screen, so a chat can open them too.
    public var answeringInvites = false
    /// Exact invitation room selected from an alert.
    public var requestedInviteRoom: String?
    /// Exact group calendar event ID selected from an alert.
    public var requestedCalendarEvent: (group: String, event: String)?
    /// Exact channel message event ID selected from an alert.
    public var requestedChannelEvent: (room: String, event: String)?
    /// What the last change to a doc's access came to, person by person.
    public var accessReport: GroupDocAccessReport?
    /// Writing is being sealed and sent for a new group doc.
    @ObservationIgnored var isAddingWriting = false
    /// Busy making, inviting or removing; buttons wait.
    public var isWorking = false {
        didSet { if isWorking { workCount += 1 } }
    }
    /// How many changes this phone has started, so slower work can tell that one happened meanwhile.
    @ObservationIgnored private(set) var workCount = 0

    public var privateMessageRevision = UUID()
    public var eventDraft: (room: String, title: String)?
    public var documentDraft: (room: String, title: String)?
    /// The group whose Add sheet is up, and what was picked there for Docs to do.
    public var addingTo: String?
    var addRequest: GroupAddChoice?
    /// The doc whose requests are to be looked at once it's open.
    var openingDocAccess: String?
    var joiningWithLink = false
    /// Starts a new message, from the screen around the pills.
    @ObservationIgnored var onNewMessage: (() -> Void)?

    /// Opens a channel's chat, with its name. The app sets it, so Groups never imports Messages.
    @ObservationIgnored public var openChannel: ((String, String) -> Void)?
    /// A channel's last line, from the chats already open in memory. Never saved.
    @ObservationIgnored public var channelPreview: ((String) -> String?)?
    var forumSort = Forum.Filter.popular
    /// Opens a channel alert directly through Messages' alert opener so the request stays arriving
    /// until the exact message event or thread exists and is selected.
    @ObservationIgnored public var channelMessageOpener: (@MainActor (NotificationTarget, UUID, String) async -> AlertOpenResult)?
    /// Optional guard letting `GroupsAlertOpening` drop stale results if a request was replaced mid-await.
    @ObservationIgnored public var isRequestCurrent: (@MainActor (UUID) -> Bool)?

    @ObservationIgnored public var quoteInChannel: ((String, String, String) -> Bool)?
    public var searchStorage: (() -> GroupSearchStore?)?
    public var transcript: (any GroupTranscript)?
    public var transcriptSource: (any GroupTranscript)? { rooms as? any GroupTranscript }
    public var openSearchMessage: ((String, String, String, String?) -> Void)?
    public var showingForum: String?
    public var makingTopic = false
    var linkedTopic: UUID?
    /// A private doc link waiting to be shown in its group.
    public var linkedDoc: GroupDocLink?
    /// A doc the Docs tab should open as soon as it appears, from a link that turned out readable.
    public var openingDoc: String?
    public var requestedHandover: String?
    /// The link it came from, which may name one file of a folder.
    @ObservationIgnored var openingFile: GroupDocLink?
    var linkedReply: UUID?

    /// A link opens only a forum this account already belongs to.
    public func openForum(_ url: URL) -> String? {
        guard url.scheme == "totality", url.host == "forum", url.pathComponents.count == 3,
              let topic = UUID(uuidString: url.pathComponents[1]), let reply = UUID(uuidString: url.pathComponents[2]),
              let named = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "room" })?.value,
              let group = group(named), channels(of: group).contains(where: { $0.kind == .forum }) else { return nil }
        let room = group.room
        showingForum = room
        linkedTopic = topic
        linkedReply = reply
        return room
    }

    @ObservationIgnored public var documentEditor: (any DocumentEditing)?
    var wikis: [String: Wiki] = [:]
    var wikiFailures = Set<String>()
    var calendars: [String: GroupCalendar] = [:] {
        didSet {
            if calendars.keys != oldValue.keys || calendars.contains(where: { room, calendar in
                guard let old = oldValue[room] else { return true }
                return calendar.items.keys != old.items.keys || calendar.cancelled != old.cancelled
            }) { alertRevision += 1 }
        }
    }
    public var calendarItemsCount: Int { calendars.values.reduce(0) { $0 + $1.items.count } }
    var calendarFailures = Set<String>()
    /// Agent jobs by group, read with each Calendar room.
    public internal(set) var agentBoards: [String: AgentBoard] = [:]
    /// Groups this phone shares free/busy with without asking, and what Ask did for groups here.
    var askReview: GroupAskReview?
    @ObservationIgnored public var showAskReview: ((String) -> Void)?
    @ObservationIgnored public var modelSettings: GroupModelSettingsProvider?
    public internal(set) var agentGrants: [AgentGrant] = []
    public internal(set) var agentActivity: [AgentActivity] = []
    /// The app copies each entry into Ask's own log, so it shows under "What it did" too.
    @ObservationIgnored public var onAgentActivity: (@MainActor (AgentActivity) -> Void)?
    /// What standing grants answered in the last day.
    @ObservationIgnored var standingAnswers: [StandingAnswer] = []
    /// Groups where this person turned on Ask.
    public internal(set) var askOn: Set<String> = []
    #if DEBUG
    /// Set only by the sample pages: keeps their made-up board, and opens a group on its Ask tab.
    @ObservationIgnored var holdsSampleBoards = false
    @ObservationIgnored var debugOpensAsk: String?
    #endif
    /// Groups this person shares their availability with, and what it reads. Only on this phone.
    public internal(set) var availabilitySharing: [String: AvailabilitySharing] = [:]
    /// Groups whose last status couldn't be sent.
    public internal(set) var availabilityFailed: Set<String> = []
    /// A sharing choice that didn't reach the group, kept so "Try again" sends that choice.
    var availabilityWanted: [String: AvailabilitySharing?] = [:]
    /// Groups that were stopped and haven't been told "hidden" yet. Kept on this phone.
    var availabilityOwed: Set<String> = []
    @ObservationIgnored var availabilityPosts: [String: Task<Void, any Error>] = [:]
    /// When the running Clock focus session ends, or nil when there isn't one.
    @ObservationIgnored public var focusingUntil: (@MainActor () -> Date?)?
    /// People the asker chose to go on without, by job; on this phone only.
    public internal(set) var skippedAgentPeople: [UUID: Set<String>] = [:]
    /// Restricted doc rooms this account requested access to via encrypted private message in this session.
    var localPendingDocRequests: Set<String> = []
    /// Kept in the sealed Groups copy (GroupsModel+Saved.swift).
    var docDeclinesKept: [String: GroupDocAccessDecline] = [:]
    var docOpenedKept: [String: Date] = [:]
    var failedAgentRequests: [String: [UUID: [String: AgentPost]]] = [:]
    /// X1 replies and X2 invites sent privately, merged back whenever `agentBoards` reloads from group history.
    var localPrivateReplies: [UUID: String] = [:]
    var localPrivateInvites: [UUID: SentInvite] = [:]
    /// Decision A3: timestamps for pending invites per group room, holding seats for 7 days.
    var redeemingLinks = Set<String>()
    var inviteTimestamps: [String: [String: Date]] = [:]
    var answeringAgentJobs = Set<UUID>()
    let agentStore: AgentLocalStore
    /// Whatever module knows the weather, for an event's page. The app sets it.
    @ObservationIgnored public var placeForecaster: (@MainActor () -> (any PlaceForecastProvider)?)?
    /// This person's busy times from their calendars, for a free/busy reply they allowed. The app sets it, so Groups
    /// never imports Calendar. Nil when no calendar can be read.
    @ObservationIgnored public var busyTimes: (@MainActor (Date, Date) async -> [DateInterval]?)?
    /// Ask, for answers from sources picked in a group. Set by the app; nil when Ask isn't set up.
    @ObservationIgnored public weak var sourceAnswering: (any SourceAnswering)?
    var visibleLayers: Set<String>
    var mutedLayers: Set<String>
    let defaults: UserDefaults?
    let muting: (any RoomMuting)?
    let muteKey: String
    var inheritedMutes: [String: [String]]
    let muteAccountID: UUID?
    var updatingMutes = false
    var needsMuteRefresh = false
    var muteRevision = 0
    let scheduler: (any ReminderScheduler)?
    var closed = false
    @ObservationIgnored var reminderTask: Task<Void, Never>?
    @ObservationIgnored public var documents: (any ContentProvider)?
    @ObservationIgnored public var openReference: ((ContentRef, String) -> Bool)?
    @ObservationIgnored public var docHosts: [GroupDocKind: any GroupDocHosting] = [:]
    public var docsLoadState: [String: GroupDocsListState] = [:] {
        // Only over groups that have been read, or a failed load offline would empty the saved copy.
        didSet { if phase == .ready { updateSaved() } }
    }
    public var docUploadState: [String: GroupDocUploadState] = [:] {
        didSet { reportFileUploads() }
    }
    /// A folder on its way into each group's Docs, by the group's room.
    var folderUploads: [String: GroupFolderUpload] = [:] {
        // Not `oldValue`: holding it would copy every list of files each time one moves on.
        didSet {
            Self.staysAwake(folderUploads.values.contains(where: \.isRunning))
            reportFolderUploads()
        }
    }
    /// Where an upload shows once its group is left.
    @ObservationIgnored var jobs = ProgressJobs.shared
    /// What the progress box was last told, by group room.
    @ObservationIgnored var folderReports: [String: FolderReport] = [:]
    @ObservationIgnored var fileReports: [String: FileReport] = [:]
    /// Set at sign-out, so nothing late reaches the next account's progress box.
    @ObservationIgnored var reportsStopped = false
    @ObservationIgnored var cancellingFromBox = false
    /// Rows read so far while a group's docs load for the first time. Only for show: the rest may still come.
    var docsArriving: [String: [GroupDocRowItem]] = [:]
    /// What `docChanges` was when the row shown for each doc was read. Nil when it isn't shown or must be read again.
    @ObservationIgnored var docChangesRead: [String: Int] = [:]
    /// Goes up each time a doc's row is changed or taken away by itself, so a longer read that began before doesn't undo it.
    @ObservationIgnored var docRowChanges: [String: Int] = [:]
    /// The whole reads of each group's docs that have started, and the latest one shown.
    @ObservationIgnored var docLoads: [String: (started: Int, shown: Int)] = [:]
    /// How long to wait before looking again for a room to put the next file in.
    @ObservationIgnored var folderPause = Duration.seconds(2)
    @ObservationIgnored var joinPause = Duration.seconds(1)
    /// How long who can open a doc still counts once Totality has been left.
    @ObservationIgnored var accessLasts = Duration.seconds(30)
    /// What's being taken out of each group's Docs, oldest first.
    var docRemovals: [String: [GroupDocRemoval]] = [:]
    @ObservationIgnored var docRemovalTasks: [String: Task<Void, Never>] = [:]
    /// How many seconds there are to undo one.
    @ObservationIgnored var docRemovalWait: TimeInterval = 5
    /// Work on a folder that Totality being left shouldn't cut off partway: a copy being made, a piece being sent.
    @ObservationIgnored var folderSteps = 0
    @ObservationIgnored var cancelledFolderIDs = Set<UUID>()
    @ObservationIgnored var continuedFolders = Set<UUID>()
    @ObservationIgnored var folderContinuations: [UUID: FolderContinuation] = [:]
    @ObservationIgnored var folderTasks: [String: Task<Void, Never>] = [:]
    /// Track the attempt, so a cancelled upload can't change a replacement's card.
    var waitingFiles: Set<UUID> = [] {
        didSet { reportFileUploads() }
    }
    /// Whether Totality is open. With it closed the message store is too, so nothing new starts.
    @ObservationIgnored var isInFront = true
    @ObservationIgnored var timesLeft = 0
    /// Groups whose docs couldn't be read because Totality was left.
    @ObservationIgnored var docsToReadAgain: Set<String> = []
    @ObservationIgnored var docUploadTasks: [String: Task<String?, Never>] = [:]
    @ObservationIgnored var poolTopUpTask: Task<Void, Never>?
    @ObservationIgnored var docLevelsTask: Task<Void, Never>?
    /// Docs whose people all have the level they should, and who was in the group then.
    @ObservationIgnored var levelledDocs: [String: Int] = [:]
    var toppingUpPoolRooms: Set<String> = []
    var pendingIncompleteDocs: [String: PendingIncompleteDoc] = [:]
    /// Changes under way here that hold people out of a database's editors' views, by that room.
    @ObservationIgnored var editorViewsHolds: [String: [UUID]] = [:]

    let rooms: any GroupRooms
    let inviteService: (any GroupInviteService)?
    let inviteSigner: (any GroupInviteSigner)?
    let inviteKeychain: GroupInviteKeychainStore?
    let inviteAccountID: UUID?
    var processingClaimedInvites = false
    struct Removal: Identifiable {
        let id: String
        let room: String
        let name: String
        var by = ""

        /// Who did it, as a username.
        var remover: String { String(by.drop { $0 == "@" }.prefix { $0 != ":" }) }
    }

    private(set) var removals: [Removal] = []
    private let dismissalKey: String?
    private let namesFile: URL?
    private(set) var cachedNames: [String: String]
    /// Where what Groups last showed is kept, sealed. Set by the app before the first load.
    @ObservationIgnored var editingDocs = Set<String>()
    @ObservationIgnored var replayingDocs = false
    @ObservationIgnored public var snapshotStore: SavedSnapshotStore?
    /// What was last shown, by room. Only for showing: see `GroupsModel+Saved`.
    var savedGroups: [String: SavedGroup] = [:]
    /// The last whole read of each forum, by its room.
    @ObservationIgnored var readForums: [String: Forum] = [:]
    // What was approved here and hasn't reached the group yet; see GroupsModel+Outbox.
    var waiting: [WaitingGroupPost] = []
    var returnedDrafts: [GroupDraft] = []
    var sendingWaiting: UUID?
    @ObservationIgnored var drainingWaiting = false
    @ObservationIgnored var writingWaiting: Task<Void, any Error>?
    @ObservationIgnored public var isNetworkDown: () -> Bool = { Outbox.shared.isOffline }
    @ObservationIgnored var savedIsRead = false
    @ObservationIgnored var savedNeedsSaving = false
    @ObservationIgnored var savedLostAccess = false
    @ObservationIgnored var restoringSaved: Task<Void, Never>?
    @ObservationIgnored var savingSaved: Task<Void, Never>?
    private var pendingNames: [String: String]?
    private var currentNames: [String: String] { pendingNames ?? cachedNames }

    static func namesURL(for account: UUID, in root: URL) -> URL {
        AccountDataMigration.folder(for: account.uuidString.lowercased(), in: root.appending(path: "Totality"))
            .appending(path: "group-names.json")
    }

    private static func discardLegacyNames(for account: UUID, in root: URL) {
        let legacy = root.appending(path: "group-names-\(account.uuidString).json")
        try? FileManager.default.removeItem(at: legacy)
    }

    /// Account changes can occur before the Groups model has been opened.
    public static func discardNames(for account: UUID, in root: URL = .cachesDirectory) {
        discardLegacyNames(for: account, in: root)
        try? FileManager.default.removeItem(at: namesURL(for: account, in: root))
    }

    /// Counts what others posted in each doc's room, so an open doc and the Docs list read it again.
    public private(set) var docChanges: [String: Int] = [:]
    /// Docs this phone already asked for a copy of since the app opened, so it asks once.
    @ObservationIgnored var askedForDocCopy = Set<String>()
    /// Docs whose copy for someone else didn't all go out.
    @ObservationIgnored var unfinishedDocCopies = Set<String>()
    /// Editors' views an access change has already waited for once, because no copy of them could be sent.
    @ObservationIgnored var waitedForEditorViewsCopy = Set<String>()
    /// Requests from an invite link whose person this phone has made a Member.
    @ObservationIgnored var linkMembersMade = Set<String>()
    /// What this phone gave people in each doc, until it has read the doc's access again. Saved, so closing the app in
    /// between doesn't leave anyone with more than they should have.
    @ObservationIgnored var uncheckedRaises: [String: [String: Int]] = [:] {
        didSet {
            if let homeKey { (defaults ?? .standard).set(uncheckedRaises, forKey: homeKey + ".raises") }
        }
    }

    private var loadNumber = 0
    var forumRevision = 0
    /// Whether a group is on screen. Nothing reloads for a group nobody is looking at.
    @ObservationIgnored private var shownGroups = 0
    @ObservationIgnored private var missedPosts = false
    @ObservationIgnored private var catchingUp: Task<Void, Never>?
    /// Several posts at once, as when a wiki page and its move arrive together, make one reload.
    @ObservationIgnored var catchUpDelay = Duration.milliseconds(600)
    /// How long a rename waits before looking for itself again.
    @ObservationIgnored var renameRecheck = Duration.milliseconds(500)

    /// Someone else posted in one of the groups' own rooms: a forum, calendar, wiki or the group itself.
    /// Text channels keep themselves up to date.
    public func posted(in room: String) {
        if !closed, groups.contains(where: { $0.docs.contains { $0.room == room && !$0.pool } }) {
            docChanges[room, default: 0] += 1
            return
        }
        guard !closed, groups.contains(where: { group in
            group.room == room || group.channels.contains { $0.room == room && $0.kind != .text && $0.kind != .voice }
        }) else { return }
        missedPosts = true
        catchUp()
    }

    /// Pulled down on a group: its rooms, and its docs when they've been opened.
    public func refreshOpenGroup(_ room: String) async {
        await load()
        if docsLoadState[room] != nil, let group = group(room) { await loadDocs(in: group) }
    }

    func appeared() {
        shownGroups += 1
        catchUp()
    }

    func disappeared() { shownGroups = max(0, shownGroups - 1) }

    private func catchUp() {
        guard missedPosts, shownGroups > 0, catchingUp == nil else { return }
        catchingUp = Task { [weak self, catchUpDelay] in
            try? await Task.sleep(for: catchUpDelay)
            guard let self else { return }
            catchingUp = nil
            guard !closed, missedPosts, shownGroups > 0 else { return }
            missedPosts = false
            await load()
        }
    }

    public init(rooms: any GroupRooms, defaults: UserDefaults? = nil, scheduler: (any ReminderScheduler)? = nil,
                accountID: UUID? = nil, cacheRoot: URL = .cachesDirectory, muting: (any RoomMuting)? = nil,
                inviteService: (any GroupInviteService)? = nil, inviteSigner: (any GroupInviteSigner)? = nil,
                inviteKeyStore: (any KeyStore)? = nil) {
        self.inviteService = inviteService
        self.inviteSigner = inviteSigner
        self.inviteAccountID = accountID
        self.inviteKeychain = inviteKeyStore.map { GroupInviteKeychainStore(store: $0) }
        if let accountID, let inviteKeychain { linkInvitees = inviteKeychain.linkInvitees(account: accountID) }
        let key = accountID.map { "groups.home.\($0.uuidString)" }
        homeKey = key
        if let key {
            let store = defaults ?? .standard
            awaitingForget = Set(store.stringArray(forKey: key + ".forget") ?? [])
            tombstones = store.dictionary(forKey: key + ".removed") as? [String: [String]] ?? [:]
            owedRoleSteps = store.dictionary(forKey: key + ".roleSteps") as? [String: [String]] ?? [:]
            handoverCopies = store.dictionary(forKey: key + ".handoverCopies") as? [String: [String]] ?? [:]
            lending = store.data(forKey: key + ".lending")
                .flatMap { try? JSONDecoder().decode([String: [UUID: GroupHandover.Lent]].self, from: $0) } ?? [:]
            follows = store.data(forKey: key + ".follows").flatMap { try? JSONDecoder().decode([String: GroupFollow].self, from: $0) } ?? [:]
            uncheckedRaises = store.dictionary(forKey: key + ".raises") as? [String: [String: Int]] ?? [:]
        }
        homeOrder = key.flatMap { defaults?.stringArray(forKey: $0 + ".order") } ?? []
        hiddenRooms = Set(key.flatMap { defaults?.stringArray(forKey: $0 + ".hidden") } ?? [])
        self.muting = muting
        muteAccountID = accountID
        let mutes = Self.muteKey(for: accountID)
        muteKey = mutes
        inheritedMutes = defaults?.dictionary(forKey: mutes) as? [String: [String]] ?? [:]
        dismissalKey = accountID.map { "groups.dismissedRemovals.\($0.uuidString)" }
        if let accountID { Self.discardLegacyNames(for: accountID, in: cacheRoot) }
        let file = accountID.map { Self.namesURL(for: $0, in: cacheRoot) }
        namesFile = file
        cachedNames = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        self.defaults = defaults
        self.scheduler = scheduler
        agentStore = AgentLocalStore(defaults: defaults, account: accountID?.uuidString ?? "local")
        agentGrants = agentStore.grants()
        agentActivity = agentStore.activity()
        standingAnswers = agentStore.standingAnswers()
        askOn = agentStore.askOn()
        availabilitySharing = agentStore.availability()
        availabilityOwed = agentStore.availabilityOwed()
        visibleLayers = Set(defaults?.stringArray(forKey: "groups.visible") ?? [])
        mutedLayers = Set(defaults?.stringArray(forKey: "groups.muted") ?? [])
        self.rooms = rooms
    }

    /// A room from before a handover finds the group as it is now, so links and open pages carry on.
    public func group(_ room: String) -> Group? {
        let current = latestRoom(room)
        return groups.first { $0.room == current }
    }

    /// Nil for a saved copy: what's saved never says what someone may do.
    public func ownRole(in group: Group) -> GroupRole? { isSaved(group) ? nil : group.role(of: ownUsername) }

    static func pair(_ group: String, _ channel: GroupChannel) -> String {
        // A changed listing must never reuse verification for a different audience.
        group + (channel.kind == .adminWiki ? " admin " : " ") + channel.room
    }

    static func docPair(_ group: String, _ doc: GroupDoc) -> String {
        // Verification cache key separates pool, inherited, and restricted docs.
        let scope = doc.pool ? "pool" : (doc.restricted ? "restricted" : "inherited")
        return "\(group) doc:\(scope) \(doc.room)"
    }

    /// The channels of a group you can open: joined, and bound to this group.
    public func channels(of group: Group) -> [GroupChannel] {
        let removed = Set(tombstones[group.room] ?? [])
        return group.channels.filter { !removed.contains($0.room) && verified.contains(Self.pair(group.room, $0)) }
    }

    /// The docs of a group you can open: joined, and bound to this group.
    public func docs(of group: Group) -> [GroupDoc] {
        let removed = Set(tombstones[group.room] ?? [])
        return group.docs.filter {
            !removed.contains($0.room)
                && verified.contains(Self.docPair(group.room, $0))
                && rooms.membership(in: $0.room) == .joined
        }
    }

    /// Unclaimed owner-allocated pool rooms you belong to.
    public func poolDocs(of group: Group) -> [GroupDoc] {
        let removed = Set(tombstones[group.room] ?? [])
        return group.docPool.filter {
            !removed.contains($0.room)
                && verified.contains(Self.docPair(group.room, $0))
                && rooms.membership(in: $0.room) == .joined
        }
    }

    /// Listed channels this device couldn't check, so a change can't be said to have reached them.
    func unchecked(in group: Group) -> [GroupChannel] {
        group.channels.filter {
            !verified.contains(Self.pair(group.room, $0)) && !mismatched.contains(Self.pair(group.room, $0))
        }
    }

    /// Retired channels this device couldn't check, so a removal can't be said to have reached them.
    func uncheckedRetired(in group: Group) -> [GroupChannel] {
        group.retired.filter {
            !($0.kind == .text && group.emptiedRooms.contains($0.room)) &&
            !verified.contains(Self.pair(group.room, $0)) && !mismatched.contains(Self.pair(group.room, $0))
        }
    }

    /// Channels the group took away whose rooms this device checked; people are still taken out of them.
    func retiredChannels(of group: Group) -> [GroupChannel] {
        group.retired.filter { verified.contains(Self.pair(group.room, $0)) }
    }

    /// The groups this person was taken out of and hasn't closed the notice for.
    var removedRooms: [(room: String, name: String)] { removals.map { ($0.room, $0.name) } }

    public func wasRemoved(from room: String) -> Bool { removals.contains { $0.room == room } }

    /// The channel's chat from before the group changed hands, for the chat itself to link to.
    public func earlierRoom(behind room: String) -> String? {
        for group in groups {
            if let channel = group.channels.first(where: { $0.room == room }) { return earlierRoom(of: channel, in: group) }
        }
        return nil
    }

    #if DEBUG
    func showSampleRemoval(room: String, name: String, by: String) {
        removals = [Removal(id: "sample-removal", room: room, name: name, by: by)]
    }
    #endif

    func dismiss(_ removal: Removal) {
        guard !closed, removals.contains(where: { $0.id == removal.id }) else { return }
        removals.removeAll { $0.id == removal.id }
        if let dismissalKey, let defaults {
            var dismissed = Set(defaults.stringArray(forKey: dismissalKey) ?? [])
            dismissed.insert(removal.id)
            defaults.set(dismissed.sorted(), forKey: dismissalKey)
        }
        var names = currentNames
        names[removal.room] = nil
        saveNames(names)
    }

    // Only names read from encrypted group history enter this device-only cache.
    private func saveNames(_ names: [String: String]) {
        guard pendingNames != nil || names != cachedNames else { return }
        if snapshotStore != nil {
            cachedNames = names
            pendingNames = nil
            saveSaved()
            return
        }
        if let namesFile {
            do {
                try FileManager.default.createDirectory(at: namesFile.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                #if os(iOS)
                try JSONEncoder().encode(names).write(to: namesFile, options: [.atomic, .completeFileProtection])
                #else
                try JSONEncoder().encode(names).write(to: namesFile, options: .atomic)
                #endif
            } catch {
                // Never use forgotten names as evidence while a replacement is pending.
                pendingNames = names
                if cachedNames.keys.contains(where: { names[$0] == nil }) {
                    try? FileManager.default.removeItem(at: namesFile)
                }
                return
            }
        }
        cachedNames = names
        pendingNames = nil
    }

    var namesToSave: [String: String] { currentNames }

    /// Names from the sealed copy, and from the file older builds kept them in.
    func adoptNames(_ names: [String: String]) {
        let older = cachedNames
        cachedNames = older.merging(names) { _, sealed in sealed }
        if !older.isEmpty { saveSaved() }
    }

    /// Names are in the sealed copy now.
    func discardNamesFile() {
        if let namesFile { try? FileManager.default.removeItem(at: namesFile) }
    }

    func clearGroupNames() {
        savedGroups = [:]
        readForums = [:]
        cachedNames = [:]
        pendingNames = nil
        removals = []
        groups = []
        if let namesFile { try? FileManager.default.removeItem(at: namesFile) }
    }

    // MARK: Loading

    public func load() async {
        #if DEBUG
        if debugDocs { return }
        #endif
        _ = await refresh(checking: nil)
        if !waiting.isEmpty, !drainingWaiting { Task { await drainWaiting() } }
        scheduleOwnedDocPoolTopUps()
        scheduleDocLevels()
        if settlesRoles, !settlingRoles { Task { await settleRoles() } }
        if movesGroups, !movingGroups { Task { await moveGroups() } }
        if settlesPages, !settlingPages { Task { await settlePages() } }
    }

    /// Only the newest refresh updates shared state. Creation still gets its own verified channels.
    func refresh(checking target: String?) async -> [GroupChannel]? {
        #if DEBUG
        if debugDocs { return nil }
        #endif
        var result: [GroupChannel]?
        guard !closed else { return result }
        if snapshotStore != nil {
            await restoreSaved()
            guard !closed else { return nil }
        }
        if groups.isEmpty && (phase != .ready || isIncomplete) { phase = .loading }
        loadNumber += 1
        let number = loadNumber
        refreshing = true
        defer { if number == loadNumber { refreshing = false } }
        if let reason = rooms.unavailableReason {
            stale = Set(groups.map(\.room))
            if groups.isEmpty { phase = .unavailable(reason) } else { notice = reason }
            return nil
        }
        do {
            let own = await rooms.ownUsername
            var read: [Group] = []
            var trouble = false
            var behind: Set<String> = []
            var elsewhere: Set<String> = []
            let joinedGroups = try await rooms.groups()
            guard !closed else { return nil }
            if number != loadNumber {
                // Superseded before reading any histories. Check just the new group without
                // applying an old membership list or accepting invites.
                guard let target, joinedGroups.contains(target),
                      let group = readGroup(try await rooms.history(of: target), room: target) else { return nil }
                var channels: [GroupChannel] = []
                for channel in group.channels {
                    if channel.kind == .adminWiki && group.role(of: own)?.manages != true { continue }
                    if rooms.membership(in: channel.room) == .joined,
                       await binding(channel, in: group) == .bound { channels.append(channel) }
                }
                return channels
            }
            let storage = searchStorage?()
            if own != ownUsername { wikis.removeAll() }
            for old in groups where !joinedGroups.contains(old.room) {
                await storage?.leave(old.room)
                forgetWiki(old)
            }
            await storage?.retain(Set(joinedGroups))
            if let storage {
                // Access to one channel can go while the group stays.
                let lost = await storage.indexedRooms().filter { rooms.membership(in: $0) != .joined }
                await storage.forget(rooms: lost)
            }
            let departed = Set(calendars.keys).union(visibleLayers).union(mutedLayers).subtracting(joinedGroups)
            if !departed.isEmpty {
                forgetCalendars(departed)
                await updateReminders()
            }
            let followed = Set(follows.values.filter(\.isDone).map(\.old))
            var missed: [String] = []
            for room in joinedGroups where !followed.contains(room) {
                if let history = try? await rooms.history(of: room), let group = readGroup(history, room: room) {
                    read.append(group)
                } else {
                    missed.append(room)
                }
            }
            let handovers = await settleHandovers(read, missed: missed, own: own)
            read = handovers.groups
            for room in missed where !handovers.hidden.contains(room) && !read.contains(where: { $0.room == room }) {
                // A group that didn't load this time keeps what it showed, rather than vanish, and Home
                // says so either way.
                if let earlier = groups.first(where: { $0.room == room }) { read.append(earlier) }
                behind.insert(room)
                trouble = true
            }
            if inviteService != nil { await refreshApplicantStatusesIfNeeded() }
            let waiting = try await rooms.invites().filter { !handovers.hides($0) }
            var roles: [SharedRoomInvite: GroupRole] = [:]
            var linkInvites: [SharedRoomInvite: PersistedJoinRequest] = [:]
            var confirmed: Set<SharedRoomInvite> = []
            for invite in waiting where invite.inviter?.isEmpty == false {
                guard await rooms.isGroupInvite(for: invite) else { continue }
                let role = await rooms.invitedRole(for: invite)
                // Nobody is ever asked in as the owner.
                guard role != .owner else { continue }
                confirmed.insert(invite)
                if let role { roles[invite] = role }
                if role == nil || role == .member, let matched = await matchTrackedLinkInvite(for: invite) { linkInvites[invite] = matched }
            }
            // A channel shows only when its group lists it, it's a channel room, and its own history names
            // that group. Channel invites that came with a group are taken up here, so a channel added while
            // you were away turns up without asking twice. One whose binding can't be read yet, as just after
            // joining while keys arrive, is kept and checked again next time, never left.
            var checked: Set<String> = []
            for group in read {
                for channel in group.channels + group.retired {
                    if channel.kind == .adminWiki && group.role(of: own)?.manages != true { continue }
                    switch rooms.membership(in: channel.room) {
                    case .joined:
                        switch await binding(channel, in: group) {
                        case .bound: checked.insert(Self.pair(group.room, channel))
                        case .unknown: trouble = true
                        case .notBound: elsewhere.insert(Self.pair(group.room, channel))
                        }
                    case .invited:
                        // Taken up only when the invite came from one of this group's admins, and left again
                        // if its history, fully read, never names the group.
                        guard group.channels.contains(channel), await rooms.isChannelRoom(channel.room) == true,
                              let inviter = await rooms.inviter(of: channel.room),
                              group.role(of: inviter)?.manages == true else { continue }
                        do {
                            try await rooms.accept(channel.room)
                        } catch {
                            trouble = true
                            continue
                        }
                        switch await binding(channel, in: group) {
                        case .bound: checked.insert(Self.pair(group.room, channel))
                        case .unknown: trouble = true
                        case .notBound:
                            elsewhere.insert(Self.pair(group.room, channel))
                            try? await rooms.leave(channel.room)
                        }
                    case .left, nil:
                        break
                    }
                }
                for doc in group.docs + group.docPool + group.retiredDocs {
                    if doc.pool && group.role(of: own)?.manages != true { continue }
                    switch rooms.membership(in: doc.room) {
                    case .joined:
                        switch await docBinding(doc, in: group) {
                        case .bound: checked.insert(Self.docPair(group.room, doc))
                        case .unknown: trouble = true
                        case .notBound: elsewhere.insert(Self.docPair(group.room, doc))
                        }
                    case .invited:
                        guard !group.retiredDocs.contains(where: { $0.room == doc.room }),
                              await rooms.isDocRoom(doc.room) == true,
                              let inviter = await rooms.inviter(of: doc.room),
                              group.role(of: inviter)?.manages == true else { continue }
                        do {
                            try await rooms.accept(doc.room)
                        } catch {
                            trouble = true
                            continue
                        }
                        switch await docBinding(doc, in: group) {
                        case .bound: checked.insert(Self.docPair(group.room, doc))
                        case .unknown: trouble = true
                        case .notBound:
                            elsewhere.insert(Self.docPair(group.room, doc))
                            try? await rooms.leave(doc.room)
                        }
                    case .left, nil:
                        break
                    }
                }
            }
            if let target, !behind.contains(target), let group = read.first(where: { $0.room == target }) {
                result = group.channels.filter { checked.contains(Self.pair(target, $0)) }
            }
            let joined = Set(checked.compactMap { $0.split(separator: " ").last.map(String.init) })
            let counts = await rooms.unreadCounts(Array(joined))
            guard !closed, number == loadNumber else { return result }
            let joinedRooms = Set(joinedGroups)
            var changes: [String: GroupMembershipChange] = [:]
            let departedRooms = Set(currentNames.keys).subtracting(joinedRooms)
            for room in departedRooms {
                changes[room] = await rooms.membershipChange(in: room)
                guard !closed, number == loadNumber else { return result }
            }
            var names = currentNames
            for group in read { names[group.room] = group.name }
            // Leaving a group's old rooms isn't news.
            for follow in follows.values where follow.isDone { names[follow.old] = nil }
            let dismissed = Set(dismissalKey.flatMap { defaults?.stringArray(forKey: $0) } ?? [])
            let displayedRemoval = removals.first?.id
            removals = []
            for room in departedRooms where changes[room] == nil { names[room] = nil }
            for (room, change) in changes {
                guard let name = names[room] else { continue }
                switch change {
                case .ownLeave:
                    names[room] = nil
                case .kicked(let by, let id), .banned(let by, let id):
                    if dismissed.contains(id) { names[room] = nil }
                    else { removals.append(Removal(id: id, room: room, name: name, by: by)) }
                }
            }
            // Membership changes come from a dictionary. A sync must not swap
            // the card under someone's finger while they're dismissing it.
            removals.sort { $0.id < $1.id }
            if let index = removals.firstIndex(where: { $0.id == displayedRemoval }), index != 0 {
                let displayed = removals.remove(at: index)
                removals.insert(displayed, at: 0)
            }
            saveNames(names)
            ownUsername = own
            forumRevision += 1
            groups = read.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            verified = checked
            stale = behind
            mismatched = elsewhere
            // Sync may confirm a join only after the failed response and an earlier
            // refresh both showed the invitation. Preserve its last verified details.
            for invite in failedJoins where partialJoins[invite.room] == nil {
                if confirmedInvites.contains(invite), rooms.membership(in: invite.room) == .joined {
                    partialJoins[invite.room] = (invite, inviteRoles[invite] ?? (verifiedLinkInvites[invite] != nil ? .member : nil), verifiedLinkInvites[invite])
                }
            }
            partialJoins = partialJoins.filter { room, partial in
                switch rooms.membership(in: room) {
                case nil: return true
                case .left: return false
                case .invited:
                    guard let current = waiting.first(where: { $0.room == room }) else { return true }
                    failedJoins.insert(current)
                    return false
                case .joined: break
                }
                guard let group = group(room), !behind.contains(room), !group.listingIncomplete,
                      let role = ownRole(in: group) else { return true }
                return group.channels.contains { channel in
                    if channel.kind == .adminWiki && !role.manages { return false }
                    if !opens(channel, in: group) { return false }
                    // A link always joins as a member. Until an admin's phone gives them their role they look
                    // like a guest with no channels, which isn't a finished join.
                    if role == .guest, partial.link == nil {
                        let membership = rooms.membership(in: channel.room)
                        guard membership == .invited || membership == .joined else { return false }
                    }
                    return !checked.contains(Self.pair(group.room, channel))
                }
            }
            let outstanding = waiting.filter { partialJoins[$0.room] == nil }
            failedJoins.formIntersection(outstanding)
            for partial in partialJoins.values where linkInvites[partial.invite] == nil {
                // Joined by a link: an admin's phone still has to add the channels, so it keeps saying so.
                if let link = partial.link { linkInvites[partial.invite] = link } else { roles[partial.invite] = partial.role }
            }
            inviteRoles = roles
            confirmedInvites = confirmed.union(partialJoins.values.map(\.invite))
            verifiedLinkInvites = linkInvites
            invites = outstanding + pendingChannels.sorted { $0.room < $1.room }
            lastIncrease = lastIncrease.filter { joined.contains($0.key) }
            for (room, count) in counts where count > (unread[room] ?? 0) {
                lastIncrease[room] = forumRevision
            }
            unread = counts
            phase = .ready
            isIncomplete = trouble
            unresolvedRooms = behind
            // What someone lost goes from the saved copy now, before the slower reads below.
            updateSaved()
            // Only the winning refresh can consume the request, once the binding is verified.
            if let request = pendingOpen, !behind.contains(request.group),
               let updated = group(request.group),
               let created = channels(of: updated).first(where: { $0.room == request.channel && $0.kind == .text }) {
                pendingOpen = nil
                openChannel?(created.room, "#\(created.name)")
            }
            let currentGroups = groups.filter { !behind.contains($0.room) }
            if snapshotStore != nil {
                Task {
                    await replayDocDrafts()
                    for group in currentGroups where !closed && folderUploads[group.room] == nil {
                        await restoreFolder(in: group)
                    }
                }
            }
            let visibleChannels: [GroupChannel] = currentGroups.flatMap { self.channels(of: $0) }
            let readable = visibleChannels.filter { $0.kind == .wiki || $0.kind == .adminWiki }
            let allowed = Set(readable.map(\.room))
            wikis = wikis.filter { allowed.contains($0.key) }
            wikiFailures = Set(groups.filter { behind.contains($0.room) }.flatMap(\.channels)
                .filter { $0.kind == .wiki || $0.kind == .adminWiki }.map(\.room))
            var loaded: [String: Wiki] = [:]
            for group in groups {
                for channel in channels(of: group) where allowed.contains(channel.room) {
                    do {
                        let wiki = try await readWiki(channel, in: group)
                        loaded[channel.room] = wiki
                    } catch {
                        guard !closed, number == loadNumber else { return result }
                        wikiFailures.insert(channel.room)
                    }
                    guard !closed, number == loadNumber else { return result }
                }
            }
            wikis = loaded
            var fresh: [String: GroupCalendar] = [:]
            var failures = Set<String>()
            for group in groups where group.channels.contains(where: { $0.kind == .calendar }) {
                do { fresh[group.room] = try await calendar(in: group) }
                catch SharedRoomError.notAllowed {
                    // Out of the calendar: its events and reminders go now, not at the next good load.
                    failures.insert(group.room)
                } catch {
                    // A passing failure keeps the last good copy, so reminders aren't lost.
                    failures.insert(group.room)
                    if let earlier = calendars[group.room] { fresh[group.room] = earlier }
                }
                guard !closed, number == loadNumber else { return result }
            }
            calendars = fresh
            calendarFailures = failures
            agentBoards = agentBoards.filter { fresh[$0.key] != nil }
            await forgetLostRooms(groups)
            guard !closed, number == loadNumber else { return result }
            updateSaved()
            await updateReminders()
            if !closed, number == loadNumber { await answerStandingAgentRequests() }
            if !closed, number == loadNumber { await refreshAvailability() }
            if !closed, number == loadNumber { await applyGroupMutes() }
            if target == nil, !closed, number == loadNumber {
                await processClaimedInviteRequests()
            }
        } catch {
            guard !closed, number == loadNumber else { return result }
            // Nothing shown can be trusted as current, so no change counts as done until a load succeeds.
            stale = Set(groups.map(\.room))
            isIncomplete = true
            if groups.isEmpty { phase = .unavailable(Self.describe(error)) } else { notice = Self.describe(error) }
        }
        return result
    }

    /// The group as it is right now, read straight from its room, for a change to act on. A refresh that
    /// another load overtook never stands in for it. Nil, with `notice` saying so, when it can't be read.
    func current(_ shown: Group) async -> Group? {
        await load()
        let room = latestRoom(shown.room)
        guard let history = try? await rooms.history(of: room), let group = readGroup(history, room: room) else {
            notice = "\(shown.name) didn't load just now. Try again in a moment."
            return nil
        }
        return waitsForCopy(group) ? nil : group
    }

    /// Bindings already checked on this device, by group and channel. A binding never goes away.
    var bound: Set<String> = []

    private func binding(_ listed: GroupChannel, in group: Group) async -> Group.Binding {
        let channel = listed.room
        let adminsOnly = listed.kind == .adminWiki
        let key = Self.pair(group.room, listed)
        if bound.contains(key) { return .bound }
        switch await rooms.isChannelRoom(channel) {
        case false?: return .notBound
        case nil: return .unknown
        case true?: break
        }
        guard let history = try? await rooms.history(of: channel) else { return .unknown }
        let result = Group.binding(history, to: group.room, owner: group.owner, adminsOnly: adminsOnly)
        if result == .bound { bound.insert(key) }
        return result
    }

    func docBinding(_ listed: GroupDoc, in group: Group) async -> Group.Binding {
        let key = Self.docPair(group.room, listed)
        if bound.contains(key) { return .bound }
        switch await rooms.isDocRoom(listed.room) {
        case false?: return .notBound
        case nil: return .unknown
        case true?: break
        }
        guard let history = try? await rooms.historyForAccessCheck(of: listed.room) else { return .unknown }
        let result = Group.binding(history, to: group.room, owner: group.owner, target: .doc)
        if result == .bound { bound.insert(key) }
        return result
    }

    /// Joined channels the group lists that weren't checked at the last load, checked now: those whose
    /// binding still can't be read, and those that turn out to be bound after all.
    func recheck(_ group: Group) async -> (unknown: [GroupChannel], bound: [GroupChannel]) {
        var unknown: [GroupChannel] = []
        var nowBound: [GroupChannel] = []
        for channel in group.channels + group.retired where rooms.membership(in: channel.room) == .joined
            && !verified.contains(Self.pair(group.room, channel)) {
            switch await binding(channel, in: group) {
            case .bound: nowBound.append(channel)
            case .unknown: unknown.append(channel)
            case .notBound: break
            }
        }
        return (unknown, nowBound)
    }

    // MARK: Making

    struct Setup {
        enum Delivery { case unsent, uncertain, confirmed }

        struct Piece {
            let name: String
            let kind: ChannelKind
            let order: Int
            var room: String?
            var binding: Delivery = .unsent
            var listing: Delivery = .unsent

            func matches(_ channel: GroupChannel) -> Bool {
                channel.kind == kind && (kind != .text || channel.name == name)
            }

            var label: String {
                switch kind {
                case .text: "#\(name)"
                case .adminWiki: "Admin wiki"
                default: name.capitalized
                }
            }
        }

        let name: String
        let template: GroupTemplate
        let showStatus: Bool
        var room: String?
        var details: Delivery = .unsent
        var posted: Bool { details == .confirmed }
        var missing: [Piece]
        let plan: [Piece]
        var total: Int { plan.count + 1 }

        /// The checklist shown while the group is made.
        var steps: [CreationStep] {
            let chats = plan.filter { $0.kind == .text }.map(\.name)
            return [
                CreationStep(title: "Group and keys", isDone: room != nil && posted),
                CreationStep(title: chats.formatted(.list(type: .and).locale(Locale(identifier: "en_US@hours=h12"))),
                             isDone: !missing.contains { $0.kind == .text }),
                CreationStep(title: "Docs and calendar", isDone: !missing.contains { $0.kind != .text }),
            ]
        }

        init(name: String, template: GroupTemplate, showStatus: Bool) {
            self.name = name
            self.template = template
            self.showStatus = showStatus
            let channels = template.channels.map { ($0, ChannelKind.text) }
                + [("forum", .forum), ("calendar", .calendar), ("wiki", .wiki), ("admin-wiki", .adminWiki)]
            plan = channels.enumerated().map { Piece(name: $0.element.0, kind: $0.element.1, order: $0.offset) }
            missing = plan
        }
    }

    struct CreationProgress {
        let stage: String
        let completed: Int
        let total: Int
        var steps: [CreationStep] = []
        /// Set once the group exists, so it can be opened while the rest is made.
        var room: String?
    }

    struct CreationStep: Equatable, Identifiable {
        let title: String
        let isDone: Bool
        var id: String { title }
    }

    private(set) var creationProgress: CreationProgress?

    #if DEBUG
    /// Halfway through making a group, for the sample screens.
    func signSample(as username: String) { ownUsername = username }

    func showSampleCreation(_ name: String) {
        var setup = Setup(name: name, template: .club, showStatus: false)
        setup.room = "!sample:totality"
        setup.details = .confirmed
        setup.missing.removeAll { $0.kind == .text }
        creationProgress = CreationProgress(stage: "Making channels", completed: 2, total: setup.total,
                                            steps: setup.steps, room: setup.room)
    }
    #endif
    private(set) var setups: [String: Setup] = [:]
    var pendingSetup: Setup? { setups.keys.sorted().first.flatMap { setups[$0] } }

    @discardableResult
    public func create(name typed: String, template: GroupTemplate, showStatus: Bool) async -> String? {
        guard let name = GroupNames.group(typed) else {
            notice = "Give the group a name of up to \(GroupNames.groupLimit) characters."
            return nil
        }
        guard !isWorking, !closed else { return nil }
        return await finish(Setup(name: name, template: template, showStatus: showStatus))
    }

    func retryCreation(in room: String? = nil) async -> String? {
        let draft = room.map { setups[$0] } ?? pendingSetup
        guard let draft, !isWorking, !closed else { return nil }
        return await finish(draft)
    }

    // A thrown send may have committed. Only a complete, readable history can establish absence.
    private func publish(_ post: GroupPost, to room: String, delivery: inout Setup.Delivery) async throws {
        if delivery == .confirmed { return }
        if delivery == .uncertain {
            let history = try await rooms.publicationHistory(of: room)
            guard history.isEncrypted, let own = await rooms.ownUsername else { throw SharedRoomError.deliveryUnknown }
            var complete = history.reachedStart
            for event in history.events {
                switch event {
                case let .post(_, sender, _, body) where sender == own && GroupPost.decode(body) == post:
                    delivery = .confirmed
                    return
                case .unreadable: complete = false
                default: break
                }
            }
            guard complete else { throw SharedRoomError.deliveryUnknown }
        }
        let body = try post.encoded()
        delivery = .uncertain
        try await rooms.post(body, to: room)
        delivery = .confirmed
    }

    private func finish(_ draft: Setup) async -> String? {
        var setup = draft
        var complete = false
        isWorking = true
        notice = nil
        defer {
            if let room = setup.room { setups[room] = complete ? nil : setup }
            creationProgress = nil
            isWorking = false
        }
        func progress(_ stage: String) {
            creationProgress = CreationProgress(stage: stage,
                completed: setup.total - setup.missing.count - (setup.posted ? 0 : 1), total: setup.total,
                steps: setup.steps, room: setup.posted ? setup.room : nil)
        }
        let room: String
        do {
            progress(setup.posted ? "Checking group…" : "Creating group…")
            if let existing = setup.room {
                room = existing
                if setup.posted && !setup.missing.isEmpty {
                    let history = try await rooms.history(of: room)
                    guard let group = readGroup(history, room: room), !group.hasUnreadable,
                          group.role(of: await rooms.ownUsername) == .owner else {
                        notice = "Couldn’t verify group ownership."
                        return nil
                    }
                    setup.missing.removeAll { piece in
                        group.channels.contains(where: piece.matches)
                    }
                }
            } else {
                let allocation = try await rooms.allocate(.group, inviting: [:])
                room = allocation.id
                setup.room = room
                try allocation.requireArrival()
            }
            if !setup.posted {
                try await publish(.group(name: setup.name, template: setup.template, showStatus: setup.showStatus),
                                  to: room, delivery: &setup.details)
            }
        } catch {
            notice = Self.describe(error)
            return nil
        }
        for var piece in setup.missing {
            progress("Setting up \(piece.label)")
            do {
                let channel: String
                if let existing = piece.room {
                    channel = existing
                } else {
                    let allocation = try await rooms.allocate(.channel, inviting: [:])
                    channel = allocation.id
                    piece.room = channel
                    try allocation.requireArrival()
                }
                try await publish(.binding(to: room, kind: piece.kind), to: channel, delivery: &piece.binding)
                try await publish(.channel(channel, name: piece.name, order: piece.order, channelKind: piece.kind),
                                  to: room, delivery: &piece.listing)
                setup.missing.removeAll { $0.order == piece.order }
            } catch {
                if let index = setup.missing.firstIndex(where: { $0.order == piece.order }) {
                    setup.missing[index] = piece
                }
            }
        }
        progress("Checking group…")
        let fresh = await refresh(checking: room)
        if !setup.missing.isEmpty {
            notice = "\(setup.name) is made, but not \(setup.missing.map(\.label).formatted(.list(type: .and)))."
        } else if let fresh, setup.plan.allSatisfy({ fresh.contains(where: $0.matches) }) {
            complete = true
        } else {
            notice = "Couldn’t load \(setup.name)."
        }
        return room
    }

    /// Adds a channel. Only the owner makes rooms, so nobody else ever becomes a channel's permanent creator.
    @discardableResult
    public func addChannel(_ typed: String, to group: Group, guests: Set<String> = [],
                           roleAccess: [UUID: RoleChannelAccess] = [:], request: UUID? = nil) async -> Bool {
        let added = await addChannel(typed, kind: .text, to: group, guests: guests, roleAccess: roleAccess, request: request)
        // People with a custom role come in only once its access to this channel is posted.
        if added, let now = self.group(group.room), now.roles.everExisted {
            isWorking = true
            defer { isWorking = false }
            _ = await settle(now, title: "Adding #\(GroupNames.channel(typed) ?? typed)")
        }
        return added
    }

    // Keep only room IDs. A stale offline replay must never undo a known removal.
    private var tombstones: [String: [String]] = [:] {
        didSet { if tombstones != oldValue { alertRevision += 1 } }
    }

    func readGroup(_ history: SharedRoomHistory, room: String) -> Group? {
        let known = Set(tombstones[room] ?? [])
        guard let group = Group.reading(history, room: room, knownRemoved: known) else { return nil }
        if group.removedRooms != known {
            tombstones[room] = group.removedRooms.sorted()
            if let homeKey { (defaults ?? .standard).set(tombstones, forKey: homeKey + ".removed") }
        }
        return group
    }

    private(set) var unfinishedDeletions: [String: [String]] = [:]
    private var awaitingForget = Set<String>() {
        didSet {
            if let homeKey { (defaults ?? .standard).set(awaitingForget.sorted(), forKey: homeKey + ".forget") }
        }
    }

    func clearChannelCopies(_ id: String) {
        loadNumber += 1
        refreshing = false
        dropChannelCopies(id)
    }

    /// The same without setting aside a refresh that's on its way.
    func dropChannelCopies(_ id: String) {
        wikis[id] = nil
        wikiFailures.remove(id)
        calendars[id] = nil
        calendarFailures.remove(id)
        unread[id] = nil
        lastIncrease[id] = nil
        if pendingOpen?.channel == id { pendingOpen = nil }
        var names = currentNames
        names[id] = nil
        saveNames(names)
        // Forum snapshots live in ForumView, which reloads on this revision.
        forumRevision += 1
    }

    func pendingDeletions(in group: Group) -> [GroupChannel] {
        guard ownRole(in: group) == .owner else { return [] }
        return group.retired.filter {
            $0.kind == .text && (verified.contains(Self.pair(group.room, $0)) ||
                awaitingForget.contains(Self.pair(group.room, $0)))
        }
    }

    func deleteChannel(_ channel: GroupChannel, in shown: Group) async -> Bool {
        guard !isWorking, !closed, channel.kind == .text else { return false }
        isWorking = true
        notice = nil
        defer { isWorking = false }
        let id = channel.room
        let key = Self.pair(shown.room, channel)
        do {
            await load()
            let history = try await rooms.publicationHistory(of: shown.room)
            guard !closed, let me = ownUsername, history.reachedStart,
                  let group = readGroup(history, room: shown.room), !group.hasUnreadable,
                  ownRole(in: group) == .owner else { throw SharedRoomError.notAllowed }

            if !awaitingForget.contains(key) {
                guard verified.contains(key), rooms.membership(in: id) == .joined else {
                    throw SharedRoomError.notAllowed
                }
                if group.channels.contains(channel) {
                    do {
                        try await rooms.post(GroupPost.channelRemoved(id).encoded(), to: group.room)
                    } catch SharedRoomError.deliveryUnknown {
                        // Only an accepted removal in server history authorizes any kicks.
                    }
                    await load()
                }
                let replay = try await rooms.publicationHistory(of: group.room)
                guard !closed, replay.reachedStart, let latest = readGroup(replay, room: group.room),
                      !latest.hasUnreadable, latest.retired.contains(channel),
                      latest.role(of: me) == .owner else { throw SharedRoomError.deliveryUnknown }

                try await rooms.lockChannel(id)
                guard !closed else { return false }
                let before = try await rooms.channelOccupants(id)
                guard before.contains(me) else { throw SharedRoomError.notAllowed }
                unfinishedDeletions[id] = before.subtracting([me]).sorted()
                for handle in before.sorted() where handle != me {
                    guard !closed else { return false }
                    try? await rooms.remove(handle, from: id)
                }
                // One fresh full roster verifies every kick and catches concurrent invites.
                let after = try await rooms.channelOccupants(id)
                guard after.contains(me), !closed else { throw SharedRoomError.notAllowed }
                let remaining = after.subtracting([me]).sorted()
                unfinishedDeletions[id] = remaining
                guard remaining.isEmpty else {
                    notice = "Still in #\(channel.name): " + remaining.map { "@\($0)" }.joined(separator: ", ")
                    return false
                }
                // Once forgotten, the owner can no longer inspect this room during future
                // member removals. Record the verified result separately from retirement.
                if !latest.emptiedRooms.contains(id) {
                    try await rooms.post(GroupPost(kind: .channelEmptied, room: id).encoded(), to: group.room)
                }
                // Saved before leaving, so a lost reply or a closed app still finds this on Retry.
                awaitingForget.insert(key)
            }
            guard !closed else { return false }
            if rooms.membership(in: id) == .joined { try await rooms.leave(id) }
            guard !closed else { return false }
            // A forget whose reply was lost leaves no local room behind to forget again.
            if rooms.membership(in: id) != nil { try await rooms.forget(id) }
            forgetSteps(in: id, of: group.room)
            clearChannelCopies(id)
            awaitingForget.remove(key)
            unfinishedDeletions[id] = nil
            verified.remove(key)
            bound.remove(key)
            await load()
            return true
        } catch {
            notice = "Couldn’t finish deleting #\(channel.name)."
            return false
        }
    }

    func renameChannel(_ channel: GroupChannel, to typed: String, in shown: Group) async -> Bool {
        guard !isWorking, !closed else { return false }
        isWorking = true
        defer { isWorking = false }
        guard let group = await current(shown), !closed else { return false }
        guard !stale.contains(group.room), !group.listingIncomplete, canRenameChannels(in: group),
              channel.kind == .text, channels(of: group).contains(channel) else {
            notice = "Can’t edit this channel. Reopen its settings and try again."
            return false
        }
        guard let name = validatedName(typed, kind: .text, in: group, excluding: channel.room) else { return false }
        if name == channel.name { return true }
        do {
            let earlier = group.renameIDs[channel.room]
            var listing = GroupPost.channel(channel.room, name: name, order: channel.order)
            let edit = UUID()
            listing.renameID = edit
            try await rooms.post(listing.encoded(), to: group.room)
            // The rename's own post starts another refresh, which takes over from this one, so what's on
            // screen can still be the old list (2026-12-23). It's looked at again until the new one is here.
            for attempt in 1...4 {
                // The list is in place well before the group's calendars, wikis and docs are, so this doesn't
                // wait for those.
                let before = loadNumber
                Task { await load() }
                while !closed {
                    let finished = loadNumber > before && !refreshing
                    if !stale.contains(group.room), let latest = self.group(group.room), !latest.listingIncomplete {
                        if latest.renameIDs[channel.room] == edit { return true }
                        if finished, latest.channels.contains(where: { $0.room != channel.room && $0.kind == .text && $0.name == name }) {
                            notice = "A channel named \(name) already exists."
                            return false
                        }
                        let theirs = latest.renameIDs[channel.room]
                        if finished, let now = latest.channels.first(where: { $0.room == channel.room })?.name, now != name,
                           now != channel.name || (theirs != nil && theirs != earlier) {
                            notice = "Someone else just renamed this channel to #\(now)."
                            return false
                        }
                    }
                    if finished { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard !closed else { return false }
                if attempt < 4 { try? await Task.sleep(for: renameRecheck * attempt) }
            }
            // The server took it and nothing beat it, so it's renamed. The list catches up at the next refresh.
            return true
        } catch {
            notice = Self.describe(error)
            return false
        }
    }

    private func validatedName(_ typed: String, kind: ChannelKind, in group: Group, excluding room: String? = nil) -> String? {
        guard let name = GroupNames.channel(typed) else {
            notice = typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Enter a channel name."
                : "Use letters, numbers and dashes, up to \(GroupNames.channelLimit) characters."
            return nil
        }
        guard !group.channels.contains(where: { $0.kind == kind && $0.room != room && $0.name == name }) else {
            notice = "A channel named \(name) already exists."
            return nil
        }
        return name
    }

    public func setUpForum(in shown: Group) async {
        guard !isWorking, let group = await current(shown), !group.listingIncomplete,
              !group.channels.contains(where: { $0.kind == .forum }) else { return }
        _ = await addChannel("forum", kind: .forum, to: group)
    }

    public func setUpCalendar(in shown: Group) async {
        guard !isWorking, let group = await current(shown), !group.listingIncomplete,
              !group.channels.contains(where: { $0.kind == .calendar }) else { return }
        _ = await addChannel("calendar", kind: .calendar, to: group)
    }

    /// Whether "/event" can open here: there's a calendar, or this person can set one up.
    public func canAddEvent(in group: Group) -> Bool {
        guard let role = ownRole(in: group), role >= .member, canPost(to: .calendar, in: group) else { return false }
        return group.channels.contains { $0.kind == .calendar } || (role == .owner && !group.listingIncomplete)
    }

    /// Opens the event editor, setting the group's calendar up first if it has none. Returns why it couldn't.
    public func startEvent(titled title: String, in shown: Group) async -> String? {
        if !shown.channels.contains(where: { $0.kind == .calendar }) { await setUpCalendar(in: shown) }
        guard let group = group(shown.room), group.channels.contains(where: { $0.kind == .calendar }) else {
            defer { notice = nil }
            return notice ?? "The calendar couldn’t be set up. Try again."
        }
        eventDraft = (group.room, title)
        return nil
    }

    public func setUpWiki(in shown: Group) async {
        for kind in [ChannelKind.wiki, .adminWiki] {
            guard !isWorking, let group = await current(shown), !group.listingIncomplete,
                  ownRole(in: group) == .owner else { return }
            if group.channels.contains(where: { $0.kind == kind }) { continue }
            guard await addChannel(kind == .wiki ? "wiki" : "admin-wiki", kind: kind, to: group) else { return }
        }
    }

    private func addChannel(_ typed: String, kind: ChannelKind, to shown: Group, guests: Set<String> = [],
                            roleAccess: [UUID: RoleChannelAccess] = [:], request: UUID? = nil) async -> Bool {
        guard !isWorking, !closed else { return false }
        isWorking = true
        defer { isWorking = false }
        let group: Group
        if kind == .text {
            // Check the latest listing without consuming the post-create refresh that opens the chat.
            guard let history = try? await rooms.history(of: shown.room), !closed,
                  let latest = readGroup(history, room: shown.room), !latest.listingIncomplete else {
                notice = "Couldn’t check channel names. Try again."
                return false
            }
            group = latest
        } else {
            group = shown
        }
        guard ownRole(in: group) == .owner else {
            notice = "Only the group's owner can add channels."
            return false
        }
        guard let name = validatedName(typed, kind: kind, in: group) else { return false }
        // Read eligible members at their current level from the server so someone
        // just removed on another phone isn't asked back in.
        let current: [SharedRoomMember]
        do {
            current = try await rooms.members(of: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        let own = ownUsername?.lowercased()
        let minimum = kind == .adminWiki ? GroupRole.manageLevel : GroupRole.member.rawValue
        func selectedGuest(_ person: SharedRoomMember) -> Bool {
            kind == .text && !person.isInvited && GroupRole(level: person.level) == .guest
                && guests.contains(person.username.lowercased())
        }
        let people = Dictionary(
            current.filter { ($0.level >= minimum || selectedGuest($0)) && $0.username.lowercased() != own && group.member($0).customRole == nil }
                .map { ($0.username, selectedGuest($0) ? GroupRole.guest.rawValue : min($0.level, GroupRole.admin.rawValue)) },
            uniquingKeysWith: { first, _ in first }
        )
        let order = (group.channels.map(\.order).max() ?? -1) + 1
        // A role's access to the new channel is posted before the channel is, so no admin's phone can add
        // someone by the role's default in between.
        let exceptions = group.roles.list.compactMap { role -> (GroupCustomRole, RoleChannelAccess)? in
            roleAccess[role.id].flatMap { $0 == role.channels ? nil : (role, $0) }
        }
        if let full = exceptions.first(where: { $0.0.channelExceptions.count >= GroupCustomRole.exceptionLimit })?.0 {
            notice = "\(full.name) already differs in \(GroupCustomRole.exceptionLimit) channels. Change some back to its default first."
            return false
        }
        guard let channel = await makeChannel(name, order: order, in: group.room, members: people, kind: kind, request: request, beforeListing: { room in
            for (role, access) in exceptions {
                // Only this one setting, so a change another admin just made to the role stays.
                try await self.rooms.post(GroupPost.roleException(role.id, room: room, access: access).encoded(), to: group.room)
            }
        }) else { return false }
        // Anyone removed from the group on another phone while this was being made is taken back out.
        var leftover: [String] = []
        if let now = try? await rooms.members(of: group.room) {
            let still = Set(now.filter { $0.level >= minimum || selectedGuest($0) }.map { $0.username.lowercased() })
            for person in people.keys where !still.contains(person.lowercased()) {
                if !(await removeAndCheck(person.lowercased(), from: channel)) { leftover.append("@\(person)") }
            }
        } else {
            leftover.append("anyone removed just now")
        }
        if !leftover.isEmpty {
            notice = "#\(name) is made, but check \(leftover.formatted(.list(type: .and))) in Members: they may have been removed from the group while it was being made."
        }
        if kind == .text, request == nil { pendingOpen = (group.room, channel) }
        await load()
        return true
    }

    private func makeChannel(_ name: String, order: Int, in group: String, members: [String: Int], kind: ChannelKind = .text, request: UUID? = nil,
                             beforeListing: (String) async throws -> Void = { _ in }) async -> String? {
        do {
            let channel = try await rooms.create(.channel, inviting: members)
            try await beforeListing(channel)
            try await publishChannel(channel, name: name, order: order, in: group, kind: kind, request: request)
            return channel
        } catch {
            notice = Self.describe(error)
            return nil
        }
    }

    private func publishChannel(_ channel: String, name: String, order: Int, in group: String, kind: ChannelKind, request: UUID?) async throws {
        try await rooms.post(GroupPost.binding(to: group, kind: kind).encoded(), to: channel)
        var listing = GroupPost.channel(channel, name: name, order: order, channelKind: kind)
        listing.requestID = request
        try await rooms.post(listing.encoded(), to: group)
    }

    // MARK: People

    /// Invites someone by handle at a role, to the group and every channel. Each step that's already done is
    /// skipped, so after a failure the same invite can be tried again, even once they've joined the group,
    /// to finish the channels. Afterwards the group's details and each channel's binding are posted again,
    /// since someone joining can't read posts from before they were invited.
    @discardableResult
    public func invite(_ typed: String, as role: GroupRole, to shown: Group) async -> Bool {
        let added = await add(typed, as: role, to: shown)
        if added { forgetLinkInvitee(typed, in: shown.room) }
        return await syncEditorViews(after: added, in: shown)
    }

    private func add(_ typed: String, as role: GroupRole, to shown: Group) async -> Bool {
        // The group as it is now, so someone another admin just removed isn't let back into its channels.
        guard let group = await current(shown) else { return false }
        guard !stale.contains(group.room) else {
            notice = "\(group.name) didn't load just now. Try again in a moment."
            return false
        }
        guard let own = ownRole(in: group), own.manages, own.grantable.contains(role) else {
            notice = "Only admins and the owner can invite people."
            return false
        }
        let handle = Self.handle(typed)
        guard !handle.isEmpty else { return false }
        let existing = group.members.first { $0.username.lowercased() == handle }
        // Someone already in keeps their role; this only fills in channels they're missing.
        let level = existing.map(\.role.rawValue) ?? role.rawValue
        if let existing, !own.manages || existing.role >= own {
            notice = "@\(handle) is already in \(group.name)."
            return false
        }
        guard canReadRoles(of: group), mayManage(handle, as: role, existing: existing, in: group) else { return false }
        guard group.roles.removed[handle] == nil else {
            notice = "@\(handle) is still being removed from \(group.name). Invite them again once that’s done."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        if let custom = existing?.customRole { return await settle(group, title: "Adding @\(handle) as \(custom.name)") }
        var failure: (any Error)?
        var added = existing == nil
        do {
            // A custom role from an earlier time in the group doesn't come back with them.
            if existing == nil { try await endEarlierRole(of: handle, in: group) }
            // Decision A3 (X13): pending invitations hold a seat for 7 days, then expire and free it.
            let inviteAt = Date()
            let expiredExisting = existing.map { $0.isInvited && isInviteExpired($0.username, in: group.room, now: inviteAt) } ?? false
            if existing == nil || expiredExisting {
                let expired = expiredPendingInvites(in: group, now: inviteAt)
                for staleInvite in expired {
                    let staleHandle = staleInvite.username.lowercased()
                    var cleaned = true
                    for channel in channels(of: group) + retiredChannels(of: group) {
                        if !(await removeAndCheck(staleHandle, from: channel.room)) { cleaned = false }
                    }
                    for doc in docs(of: group) + poolDocs(of: group) + retiredDocs(of: group) {
                        if !(await removeAndRotate(staleHandle, from: doc.room)) { cleaned = false }
                    }
                    if cleaned, await removeAndCheck(staleHandle, from: group.room) {
                        clearInviteTimestamp(staleInvite.username, in: group.room)
                    }
                }
                let fresh = try await rooms.freshMembers(of: group.room)
                let usedSeats = fresh.filter { member in
                    guard member.isInvited else { return true }
                    return member.username.lowercased() != handle
                        && !isInviteExpired(member.username, in: group.room, now: inviteAt)
                }.count
                guard usedSeats < GroupLimits.maxMembers else {
                    notice = "This group is full (\(GroupLimits.maxMembers) people, including pending invitations that hold a seat for 7 days)."
                    return false
                }
            }
            if existing == nil || expiredExisting {
                let freshHas = try await rooms.freshMembers(of: group.room).contains { $0.username.lowercased() == handle }
                if !freshHas { try await rooms.invite(handle, level: level, to: group.room) }
                recordInviteTimestamp(handle, in: group.room, at: inviteAt)
            }
            // A Guest is added to channels one at a time, from their member page, never all at once.
            for channel in channels(of: group) where level >= GroupRole.member.rawValue {
                if channel.kind == .adminWiki && level < GroupRole.manageLevel { continue }
                do {
                    let present = try await rooms.members(of: channel.room).contains { $0.username.lowercased() == handle }
                    if !present {
                        try await rooms.invite(handle, level: level, to: channel.room)
                        added = true
                    }
                    try await rooms.post(GroupPost.binding(to: group.room, kind: channel.kind).encoded(), to: channel.room)
                } catch {
                    failure = failure ?? error
                }
            }
            if level >= GroupRole.manageLevel {
                for pool in poolDocs(of: group) {
                    do {
                        let present = try await rooms.members(of: pool.room).contains { $0.username.lowercased() == handle }
                        if !present {
                            try await rooms.invite(handle, level: GroupRole.admin.rawValue, to: pool.room)
                            added = true
                        }
                        try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), to: pool.room)
                    } catch {
                        failure = failure ?? error
                    }
                }
            }
            for doc in docs(of: group) where !doc.restricted {
                // Re-read fresh group history before every doc invite and skip if restricted concurrently.
                do {
                    let freshHistory = try await rooms.historyForAccessCheck(of: group.room)
                    guard let latestGroup = readGroup(freshHistory, room: group.room),
                          let latestDoc = latestGroup.docs.first(where: { $0.room == doc.room }),
                          !latestDoc.pool, !latestDoc.restricted else { continue }
                    guard level >= GroupRole.member.rawValue else { continue }
                    guard !latestGroup.docsChangedByAdmin.contains(latestDoc.room) else {
                        failure = failure ?? SharedRoomError.failed("Some docs weren’t shared with them. The group’s owner can check who reads those docs.")
                        continue
                    }
                    guard let docLevel = level >= GroupRole.manageLevel
                        ? GroupRole.admin.rawValue
                        : latestGroup.docDefault.powerLevel else { continue }
                    let present = try await rooms.freshMembers(of: doc.room).contains { $0.username.lowercased() == handle }
                    if !present {
                        try await rooms.invite(handle, level: docLevel, to: doc.room)
                        added = true
                    }
                    try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), to: doc.room)
                    try await postDocSnapshotIfPossible(latestDoc, in: latestGroup)
                } catch {
                    failure = failure ?? error
                }
            }
            if (level >= GroupRole.member.rawValue && !unchecked(in: group).isEmpty) || !uncheckedInheritedOrPoolDocs(in: group, forLevel: level).isEmpty {
                failure = failure ?? SharedRoomError.failed("Some channels haven't loaded on this phone.")
            }
            // If they were removed or left on another phone meanwhile, the channel invites are taken back.
            let now = try await rooms.freshMembers(of: group.room)
            if let person = now.first(where: { $0.username.lowercased() == handle }) {
                if level >= GroupRole.manageLevel && person.level < GroupRole.manageLevel {
                    for channel in channels(of: group) where channel.kind == .adminWiki {
                        _ = await removeAndCheck(handle, from: channel.room)
                    }
                    for pool in poolDocs(of: group) {
                        _ = await removeAndRotate(handle, from: pool.room)
                    }
                    failure = failure ?? SharedRoomError.notAllowed
                }
                if person.level < GroupRole.member.rawValue, level >= GroupRole.member.rawValue {
                    for doc in docs(of: group) where !doc.restricted {
                        _ = await removeAndRotate(handle, from: doc.room)
                    }
                    failure = failure ?? SharedRoomError.notAllowed
                } else if level >= GroupRole.manageLevel && person.level < GroupRole.manageLevel {
                    let latestGroup = (try? await rooms.historyForAccessCheck(of: group.room))
                        .flatMap { readGroup($0, room: group.room) } ?? group
                    for doc in docs(of: group) where !doc.restricted {
                        guard let latestDoc = latestGroup.docs.first(where: { $0.room == doc.room }),
                              !latestDoc.pool, !latestDoc.restricted else { continue }
                        if let docLevel = latestGroup.docDefault.powerLevel {
                            if let members = try? await rooms.freshMembers(of: doc.room),
                               members.contains(where: { $0.username.lowercased() == handle }) {
                                try? await rooms.setLevel(docLevel, for: handle, in: doc.room)
                            }
                        } else {
                            _ = await removeAndRotate(handle, from: doc.room)
                        }
                    }
                }
            } else {
                for channel in channels(of: group) { _ = await removeAndCheck(handle, from: channel.room) }
                for doc in docs(of: group) + poolDocs(of: group) { _ = await removeAndRotate(handle, from: doc.room) }
                failure = failure ?? SharedRoomError.failed("@\(handle) isn't in the group any more.")
            }
            let stillManages = (now.first { $0.username.lowercased() == handle }?.level ?? 0) >= GroupRole.manageLevel
            try await repostDetails(of: group, includeAdmins: stillManages)
        } catch {
            failure = failure ?? error
        }
        if let failure {
            notice = "@\(handle)'s invite didn't fully go through: \(Self.describe(failure)) Invite them again to finish."
        } else if !added {
            notice = "@\(handle) is already in \(group.name) and every eligible channel."
        }
        await load()
        return failure == nil
    }

    /// Once a group has custom roles, only someone whose phone understands them can be an admin: an older app
    /// would undo levels it doesn't know.
    private func mayManage(_ handle: String, as role: GroupRole, existing: GroupMember?, in group: Group) -> Bool {
        guard role.manages, existing?.role.manages != true, !group.roles.list.isEmpty, !group.roles.supports.contains(handle) else { return true }
        notice = existing == nil ? "This group has its own roles, so invite @\(handle) as a Member first."
            : "@\(handle) needs to open the latest Totality before becoming an admin here."
        return false
    }

    /// The whole group in one snapshot, posted again for anyone who joined after what came before.
    func repostDetails(of cached: Group, includeAdmins: Bool) async throws {
        // Read fresh so a late joiner also sees a rename made on another phone.
        guard let group = readGroup(try await rooms.history(of: cached.room), room: cached.room), !group.listingIncomplete else {
            throw SharedRoomError.failed("This phone can't read all of the group yet, so it can't bring them up to date.")
        }
        try await rooms.post(GroupPost.snapshot(of: group).encoded(), to: group.room)
        if let channel = channels(of: group).first(where: { $0.kind == .forum }) {
            let forum = try await forum(in: group)
            guard !forum.hasUnreadable else {
                throw SharedRoomError.failed("This phone can't read all of the forum yet.")
            }
            for chunk in try forum.snapshots() { try await rooms.post(chunk, to: channel.room) }
        }
        if let channel = channels(of: group).first(where: { $0.kind == .calendar }) {
            let calendar = try await calendar(in: group)
            guard !calendar.hasUnreadable else {
                throw SharedRoomError.failed("This phone can't read all of the calendar yet.")
            }
            for chunk in try calendar.snapshots() { try await rooms.post(chunk, to: channel.room) }
        }
        for channel in channels(of: group) where channel.kind == .wiki || (includeAdmins && channel.kind == .adminWiki) {
            try await postWikiSnapshot(channel, in: group)
        }
    }

    // MARK: Forum

    func forum(in group: Group) async throws -> Forum {
        guard let channel = channels(of: group).first(where: { $0.kind == .forum }),
              let role = ownRole(in: group), role >= .member else { throw SharedRoomError.notAllowed }
        let history = try await rooms.history(of: channel.room)
        guard history.isEncrypted else { throw SharedRoomError.notEncrypted }
        let forum = Forum.reading(history: history, group: group)
        guard !closed, channels(of: group).contains(channel) else { throw SharedRoomError.notAllowed }
        readForums[channel.room] = forum
        updateSaved()
        return forum
    }

    /// Redact only events this device saw the author send. A snapshot can hold other people's posts too.
    func send(_ post: ForumPost, in shown: Group) async throws {
        guard let group = group(shown.room), let role = ownRole(in: group), role >= .member,
              let channel = channels(of: group).first(where: { $0.kind == .forum }), canPost(in: channel, of: group) else { throw SharedRoomError.notAllowed }
        try checkNotCopying(group)
        var redact: [String] = []
        if post.kind == .remove, let id = post.id {
            let forum = try await forum(in: group)
            guard let item = forum.items[id], role.manages || item.author == ownUsername else { throw SharedRoomError.notAllowed }
            redact = forum.events[id] ?? []
            if role.manages {
                for reply in forum.replies(to: item) { redact += forum.events[reply.id] ?? [] }
            }
        }
        try await rooms.post(post.encoded(), to: channel.room)
        if post.kind == .remove, let id = post.id {
            await searchStorage?()?.removeItem(id, channel: channel.room, group: group.room)
        }
        for event in redact {
            do { try await rooms.redact(event, in: channel.room) }
            catch { notice = "Removed from the forum, but some earlier messages couldn't be redacted." }
        }
        forumRevision += 1
    }

    /// Changes someone's role in every channel, then the group room. Channels go first, so someone stepping
    /// down never keeps an admin's powers in a channel while the group shows them lower. A channel that
    /// didn't take is listed in `unfinishedRoles`, and the group's own role waits, so trying again finishes it.
    @discardableResult
    public func setRole(_ role: GroupRole, for shown: GroupMember, in shownGroup: Group) async -> Bool {
        await setRole(role, for: shown, in: shownGroup, keepingCustomRole: false)
    }

    func setRole(_ role: GroupRole, for shown: GroupMember, in shownGroup: Group, keepingCustomRole: Bool) async -> Bool {
        let now = group(shownGroup.room) ?? shownGroup
        // Ending a custom role goes through `settle`, where docs and the editors' views wait for the owner's phone.
        let waits = !keepingCustomRole && !role.manages && ownRole(in: now) != .owner && now.roles.assigned[shown.username.lowercased()] != nil
        let changed = await changeRole(role, for: shown, in: shownGroup, keepingCustomRole: keepingCustomRole)
        await syncLinkKeys(in: shownGroup.room)
        if changed { forgetLinkInvitee(shown.username, in: shownGroup.room) }
        return waits ? changed : await syncEditorViews(after: changed, in: shownGroup)
    }

    private func changeRole(_ role: GroupRole, for shown: GroupMember, in shownGroup: Group, keepingCustomRole: Bool) async -> Bool {
        // The group as it is now, so a channel added on another phone a moment ago is included.
        guard let group = await current(shownGroup) else { return false }
        guard let member = group.members.first(where: { $0.username.lowercased() == shown.username.lowercased() }) else {
            notice = "@\(shown.username) isn't in \(group.name) any more."
            return false
        }
        guard let own = ownRole(in: group), own.canChange(member.role, to: role), own.grantable.contains(role) else {
            notice = "You can change roles only for people below you."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        let handle = member.username.lowercased()
        guard canReadRoles(of: group), mayManage(handle, as: role, existing: member, in: group) else { return false }
        if !keepingCustomRole, !role.manages, member.role == .member, group.roles.assigned[handle] != nil {
            // They keep the custom role until every room has let go of it. Ended first, a change that stopped half
            // way would leave them a plain Member, with more than the role gave. Becoming an Admin ends it by itself.
            do {
                try await rooms.post((role == .guest ? GroupPost.memberLowered(handle) : .roleAssigned(nil, to: handle)).encoded(), to: group.room)
            } catch {
                notice = Self.describe(error)
                return false
            }
            guard let updated = await self.group(group, showing: { role == .guest ? $0.lowering.contains(handle) : $0.assigned[handle] == nil }) else {
                if notice == nil { notice = "Couldn’t confirm @\(member.username)’s role. Try again." }
                return false
            }
            return await settle(updated, title: "Making @\(member.username) a \(role.name)")
        }
        var missed = unchecked(in: group).map(\.name)
            + uncheckedInheritedOrPoolDocs(in: group, forLevel: max(role.rawValue, member.role.rawValue)).map { _ in "docs" }
        if group.hasUnreadable { missed.append("channels this phone can't read yet") }
        if stale.contains(group.room) { missed.append("channels added on another phone") }
        var raised: [String] = []
        if role < member.role { missed += await closeEditorViews(to: handle, becoming: role, in: group) }
        if !role.manages {
            missed += await revokeAdminWikis(handle, in: group)
            missed += await revokePoolRooms(handle, in: group)
            if member.role == .admin {
                missed += await capRestrictedAdminDocs(handle, to: role, in: group)
            }
        }
        for channel in channels(of: group) where channel.kind != .adminWiki {
            do {
                let inIt = try await rooms.members(of: channel.room).contains { $0.username.lowercased() == handle }
                if role == .guest {
                    // A Guest is in only the channels an admin chooses afterwards, so they leave every one now.
                    if inIt, !(await removeAndCheck(handle, from: channel.room)) { missed.append(channel.name) }
                    continue
                }
                if inIt {
                    try await rooms.setLevel(role.rawValue, for: member.username, in: channel.room)
                    if role > member.role { raised.append(channel.room) }
                } else {
                    try await rooms.invite(member.username, level: role.rawValue, to: channel.room)
                    if role > member.role { raised.append(channel.room) }
                    try await rooms.post(GroupPost.binding(to: group.room, kind: channel.kind).encoded(), to: channel.room)
                }
            } catch {
                missed.append(channel.name)
            }
        }
        for doc in docs(of: group) where !doc.restricted {
            do {
                let freshHistory = try await rooms.historyForAccessCheck(of: group.room)
                guard let latestGroup = readGroup(freshHistory, room: group.room),
                      let latestDoc = latestGroup.docs.first(where: { $0.room == doc.room }),
                      !latestDoc.pool, !latestDoc.restricted else { continue }
                let docMembers = try await rooms.freshMembers(of: doc.room)
                let inIt = docMembers.contains { $0.username.lowercased() == handle }
                if role == .guest {
                    if inIt {
                        if await removeAndCheck(handle, from: doc.room) {
                            try await rooms.rotateSession(in: doc.room)
                        } else {
                            missed.append("doc \(doc.room)")
                        }
                    }
                    continue
                }
                guard let docLevel = role.manages
                    ? GroupRole.admin.rawValue
                    : latestGroup.docDefault.powerLevel else {
                    if inIt {
                        if await removeAndCheck(handle, from: doc.room) {
                            try await rooms.rotateSession(in: doc.room)
                        } else {
                            missed.append("doc \(doc.room)")
                        }
                    }
                    continue
                }
                if inIt {
                    try await rooms.setLevel(docLevel, for: member.username, in: doc.room)
                    if role > member.role { raised.append(doc.room) }
                } else {
                    try await rooms.invite(member.username, level: docLevel, to: doc.room)
                    if role > member.role { raised.append(doc.room) }
                    try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), to: doc.room)
                    try await postDocSnapshotIfPossible(latestDoc, in: latestGroup)
                }
            } catch {
                missed.append("doc \(doc.room)")
            }
        }
        // If they were removed on another phone meanwhile, any channel invite just sent is taken back.
        if let now = try? await rooms.freshMembers(of: group.room), !now.contains(where: { $0.username.lowercased() == handle }) {
            for channel in channels(of: group) { _ = await removeAndCheck(handle, from: channel.room) }
            for doc in docs(of: group) + poolDocs(of: group) { _ = await removeAndRotate(handle, from: doc.room) }
            notice = "@\(handle) isn't in \(group.name) any more."
            await load()
            return false
        }
        if missed.isEmpty {
            do {
                try await rooms.setLevel(role.rawValue, for: member.username, in: group.room)
                if role > member.role { raised.append(group.room) }
            } catch {
                missed.append(group.name)
            }
        }
        if missed.isEmpty, role.manages {
            for channel in channels(of: group) where channel.kind == .adminWiki {
                do {
                    let members = try await rooms.members(of: channel.room)
                    if !members.contains(where: { $0.username.lowercased() == handle }) {
                        try await rooms.invite(handle, level: role.rawValue, to: channel.room)
                    }
                    try await rooms.post(GroupPost.binding(to: group.room, kind: channel.kind).encoded(), to: channel.room)
                    try await postWikiSnapshot(channel, in: group)
                } catch {
                    missed.append(channel.name)
                }
            }
            for pool in poolDocs(of: group) {
                do {
                    let members = try await rooms.freshMembers(of: pool.room)
                    if !members.contains(where: { $0.username.lowercased() == handle }) {
                        try await rooms.invite(handle, level: role.rawValue, to: pool.room)
                    }
                    try await rooms.post(GroupPost.docBinding(to: group.room).encoded(), to: pool.room)
                } catch {
                    missed.append("doc pool")
                }
            }
        }
        var rollbackBlocked = false
        if !missed.isEmpty, role > member.role {
            // Put back at a Member's level below, so the rooms are compared with a custom role again.
            settledRoles[group.room] = nil
            let wikis = await revokeAdminWikis(handle, in: group)
            let retained = wikis + (await revokePoolRooms(handle, in: group))
            missed += retained
            // Keep the promotion in place until restricted membership is confirmed gone.
            rollbackBlocked = !retained.isEmpty && raised.contains(group.room)
            for room in raised where !rollbackBlocked {
                if docs(of: group).contains(where: { $0.room == room }) {
                    if member.role == .guest || group.docDefault.powerLevel == nil {
                        if !(await removeAndRotate(handle, from: room)) {
                            missed.append("doc (still raised)")
                        }
                    } else if let rollbackLevel = group.docDefault.powerLevel {
                        guard (try? await rooms.setLevel(rollbackLevel, for: member.username, in: room)) == nil else { continue }
                        missed.append("doc (still raised)")
                    }
                    continue
                }
                guard (try? await rooms.setLevel(member.role.rawValue, for: member.username, in: room)) == nil else { continue }
                let name = group.channels.first(where: { $0.room == room })?.name ?? group.name
                missed.append("\(name) (still raised)")
            }
        }
        var unfinished = unfinishedRoles[group.room] ?? [:]
        unfinished[handle] = missed.isEmpty ? nil : missed
        unfinishedRoles[group.room] = unfinished.isEmpty ? nil : unfinished
        if rollbackBlocked {
            notice = "@\(handle) is still an admin. Wiki access couldn't be revoked. Try again."
        } else if !missed.isEmpty {
            notice = "@\(handle)'s role didn't change in \(Self.places(missed, group: group)) yet. Try again."
        }
        await load()
        return missed.isEmpty
    }

    /// Removes someone from every channel, then the group, and checks each one took. What they wrote stays.
    /// Only channels bound to this group are touched; any the group lists that this device couldn't check
    /// count as not done, so a removal never says it finished while they might still be reading.
    @discardableResult
    public func remove(_ member: GroupMember, from shown: Group) async -> Bool {
        // The group as it is now, so a channel added on another phone a moment ago is included.
        guard let group = await current(shown) else { return false }
        guard let own = ownRole(in: group), own.canChange(member.role, to: .guest) || (own.manages && member.isInvited && member.role < own) else {
            notice = "You can remove only people below you."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        let handle = member.username.lowercased()
        forgetLinkInvitee(handle, in: group.room)
        var stillIn = (unchecked(in: group) + uncheckedRetired(in: group)).map(\.name)
            + uncheckedDocsForRemoval(in: group).map { $0.pool ? "doc pool" : "doc" }
        if group.hasUnreadable { stillIn.append("channels this phone can't read yet") }
        if stale.contains(group.room) { stillIn.append("channels added on another phone") }
        for channel in channels(of: group) + retiredChannels(of: group) {
            if !(await removeAndCheck(handle, from: channel.room)) { stillIn.append(channel.name) }
        }
        // The next loop is what counts for being out; this keeps other admins' phones from letting them back in.
        for doc in docs(of: group) { _ = await closeEditorViews(of: doc, to: { $0.username.lowercased() == handle }, in: group) }
        for doc in docs(of: group) + poolDocs(of: group) + retiredDocs(of: group) {
            if !(await removeAndRotate(handle, from: doc.room)) { stillIn.append(doc.pool ? "doc pool" : "doc") }
        }
        // The room keeps a level after someone's gone. A role that invites can't set one, so they'd come back
        // with it.
        if stillIn.isEmpty, group.roles.everExisted { try? await rooms.setLevel(0, for: handle, in: group.room) }
        await releaseEditorViews(in: group)
        if stillIn.isEmpty, !(await removeAndCheck(handle, from: group.room)) { stillIn.append(group.name) }
        var unfinished = unfinishedRemovals[group.room] ?? [:]
        unfinished[handle] = stillIn.isEmpty ? nil : stillIn
        unfinishedRemovals[group.room] = unfinished.isEmpty ? nil : unfinished
        if stillIn.isEmpty { await removeFromEarlierRooms(handle, of: group) }
        if !stillIn.isEmpty {
            notice = "@\(handle) may still be in \(Self.places(stillIn, group: group)). Try again."
        }
        await load()
        await syncLinkKeys(in: group.room)
        return stillIn.isEmpty
    }

    private static func places(_ names: [String], group: Group) -> String {
        names.map { $0 == group.name || $0.contains(" ") ? $0 : "#\($0)" }.formatted(.list(type: .and))
    }

    private func revokeAdminWikis(_ handle: String, in group: Group) async -> [String] {
        var missed = uncheckedRetired(in: group).filter { $0.kind == .adminWiki }.map(\.name)
        for channel in channels(of: group) + retiredChannels(of: group) where channel.kind == .adminWiki {
            if !(await removeAndCheck(handle, from: channel.room)) {
                missed.append("\(channel.name) (access not revoked)")
            }
        }
        return missed
    }

    func removeAndCheck(_ handle: String, from room: String) async -> Bool {
        let present = { (members: [SharedRoomMember]) in members.contains { $0.username.lowercased() == handle } }
        guard let before = try? await rooms.freshMembers(of: room) else { return false }
        if !present(before) { return true }
        try? await rooms.remove(handle, from: room)
        guard let after = try? await rooms.freshMembers(of: room) else { return false }
        return !present(after)
    }

    func removeAndRotate(_ handle: String, from room: String) async -> Bool {
        let present = { (members: [SharedRoomMember]) in members.contains { $0.username.lowercased() == handle } }
        guard let before = try? await rooms.freshMembers(of: room) else { return false }
        if !present(before) { return true }
        try? await rooms.remove(handle, from: room)
        guard let after = try? await rooms.freshMembers(of: room), !present(after) else { return false }
        do {
            try await rooms.rotateSession(in: room)
            return true
        } catch {
            return false
        }
    }

    /// Whether this account can leave `group` now. Owners must transfer ownership first (Decision A4).
    public func canLeave(_ group: Group) -> Bool {
        ownRole(in: group) != .owner
    }

    /// Leaves every channel and the group. The owner can't leave while they own it (Decision A4: leaving
    /// never deletes the group; another member must accept ownership first).
    @discardableResult
    public func leave(_ shown: Group) async -> Bool {
        guard let group = await current(shown) else { return false }
        guard ownRole(in: group) != .owner else {
            notice = "Choose a new owner first. Once they accept ownership, you can leave \(group.name). Leaving never deletes the group."
            return false
        }
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        // Every channel first, checked, so nobody leaves the group while a channel still sends to them.
        let rechecked = await recheck(group)
        let recheckedDocs = await recheckDocs(group)
        var stuck = rechecked.unknown.map { "#\($0.name)" } + recheckedDocs.unknown.map { _ in "a doc" }
        // Leaving only needs a complete list of channels, which a later snapshot can supply.
        if group.listingIncomplete { stuck.append("channels this phone can't read yet") }
        // Only channels bound to this group: a room some admin merely listed is never left on its say-so.
        if stale.contains(group.room) { stuck.append("channels added on another phone") }
        for channel in channels(of: group) + retiredChannels(of: group) + rechecked.bound {
            try? await rooms.leave(channel.room)
            if rooms.membership(in: channel.room) != .left { stuck.append("#\(channel.name)") }
        }
        for doc in docs(of: group) + poolDocs(of: group) + retiredDocs(of: group) + recheckedDocs.bound {
            try? await rooms.leave(doc.room)
            if rooms.membership(in: doc.room) != .left { stuck.append(doc.pool ? "doc pool" : "a doc") }
        }
        guard stuck.isEmpty else {
            notice = "You're still in \(stuck.formatted(.list(type: .and))). Check your connection and try leaving again."
            await load()
            return false
        }
        await withdrawHikingRecord(from: group)
        do {
            try await rooms.leave(group.room)
            await searchStorage?()?.leave(group.room)
            forgetWiki(group)
            forgetCalendars([group.room])
            endSharingWhereLeft()
            await updateReminders()
        } catch {
            notice = Self.describe(error)
            await load()
            return false
        }
        await load()
        return true
    }

    // MARK: Invites to you

    public func accept(_ invite: SharedRoomInvite) async {
        guard !isWorking, joining == nil, invites.contains(invite) else { return }
        failedDecline = nil
        isWorking = true
        joining = invite
        var isDone = false
        defer {
            joining = nil
            if !isDone { isWorking = false }
        }
        if pendingChannels.contains(invite) {
            await load()
            return
        }
        // Checked again now: still the same person's invitation to a group, with the role it was shown with.
        let link = verifiedLinkInvites[invite]
        let role = inviteRoles[invite] ?? (link != nil ? .member : nil)
        var stillTrue = await rooms.isGroupInvite(for: invite) && confirmedInvites.contains(invite)
        if let shown = inviteRoles[invite] {
            stillTrue = await rooms.invitedRole(for: invite) == shown && stillTrue
        } else if verifiedLinkInvites[invite] != nil {
            stillTrue = await rooms.isRoomEncrypted(invite.room) && stillTrue
        }
        guard stillTrue else {
            await load()
            if !confirmedInvites.contains(invite), invites.contains(invite) {
                failedJoins.insert(invite)
            }
            return
        }
        do {
            try await rooms.accept(invite.room)
        } catch {
            // A lost response can follow a committed join. Only retry the group
            // when Matrix still reports an invitation.
            if rooms.membership(in: invite.room) == .invited {
                failedJoins.insert(invite)
                await load()
                return
            }
        }
        partialJoins[invite.room] = (invite, role, link)
        await load()
        // What's in the group gets here a moment after joining it, so that isn't called a failure yet. An admin's phone
        // adds the channels after a link, which can take any time. Nothing else has to wait for it.
        isWorking = false
        isDone = true
        for wait in 0..<3 where partialJoins[invite.room] != nil && !waitsForAdmin(invite) && !closed {
            try? await Task.sleep(for: joinPause * (1 << wait))
            await load()
        }
    }

    /// Accepts an invitation. When tapped directly from Home (`openImmediately`), opens the pending
    /// "Joining" group screen at once instead of waiting on Home (HOME-12).
    public func join(_ invite: SharedRoomInvite, openImmediately: Bool = false) async {
        joinedHere.insert(invite.room)
        if openImmediately, groupToOpen == nil {
            groupToOpen = invite.room
        }
        await accept(invite)
        openJoined()
    }

    /// What `joinAskedFor` depends on: the invitations, and which of them they've already answered.
    var askedFor: [[SharedRoomInvite]] { [invites, invites.filter(hasAnswered)] }

    /// Someone who pressed Join on a link has already answered, so the invitation it brings is accepted for them.
    /// `accept` checks again that it's the one the link promised. Each is tried once; after that it's theirs to press.
    func joinAskedFor() async {
        openJoined()
        for invite in invites where hasAnswered(invite) && confirmedInvites.contains(invite)
            && !pendingChannels.contains(invite) && !failedJoins.contains(invite) && !isWorking && joining == nil && triedToJoin.insert(invite).inserted {
            await join(invite)
        }
    }

    private func openJoined() {
        guard let room = joinedHere.first(where: { room in
            groups.contains { $0.room == room } && !invites.contains { $0.room == room }
        }) else { return }
        joinedHere.remove(room)
        forgetAsking(in: room)
        groupToOpen = room
    }

    public func decline(_ invite: SharedRoomInvite) async {
        guard !isWorking, invites.contains(invite), !pendingChannels.contains(invite) else { return }
        isWorking = true
        defer { isWorking = false }
        failedDecline = nil
        // First, so an answer lost on the way can't leave them joining by themselves.
        forgetAsking(in: invite.room)
        guard rooms.membership(in: invite.room) == .invited else {
            await load()
            return
        }
        do {
            try await rooms.leave(invite.room)
        } catch {
            failedDecline = invite
            return
        }
        // Only when no other group from the same person is waiting, since then the channels could be either's.
        let others = invites.filter { $0.room != invite.room && $0.inviter?.lowercased() == invite.inviter?.lowercased() }
        if others.isEmpty, !isIncomplete, stale.isEmpty, let inviter = invite.inviter?.lowercased(), let channels = try? await rooms.channelInvites() {
            // Never a channel one of your groups lists, even if the same person invited you to both.
            let listed = Set(groups.flatMap { $0.channels + $0.retired }.map(\.room))
            for channel in channels where channel.inviter?.lowercased() == inviter && !listed.contains(channel.room) {
                try? await rooms.leave(channel.room)
            }
            if let docInvites = try? await rooms.docInvites() {
                let listedDocs = Set(groups.flatMap { $0.docs + $0.docPool + $0.retiredDocs }.map(\.room) + groups.compactMap(\.linksRoom))
                for doc in docInvites where doc.inviter?.lowercased() == inviter && !listedDocs.contains(doc.room) {
                    try? await rooms.leave(doc.room)
                }
            }
        }
        await load()
    }

    // MARK: Settings

    /// Renames the group or changes its settings. Admins and the owner only.
    @discardableResult
    public func update(
        _ shown: Group, name typed: String, showStatus: Bool, adminTags: Bool? = nil,
        isPublic: Bool? = nil, summary: String? = nil
    ) async -> Bool {
        // The group as it is now: this screen may be from before the role was taken away.
        guard let group = await current(shown) else { return false }
        guard ownRole(in: group)?.manages == true else {
            notice = "Only admins and the owner can change the group."
            return false
        }
        guard let name = GroupNames.group(typed) else {
            notice = "Give the group a name of up to \(GroupNames.groupLimit) characters."
            return false
        }
        let cleanedSummary = String((summary ?? group.summary)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(GroupPost.summaryLimit))
        do {
            try await rooms.post(GroupPost.group(
                name: name, template: group.template, showStatus: showStatus,
                adminTags: adminTags ?? group.adminTags, docDefault: group.docDefault,
                isPublic: isPublic ?? group.isPublic,
                summary: cleanedSummary.isEmpty ? nil : cleanedSummary
            ).encoded(), to: group.room)
        } catch {
            notice = Self.describe(error)
            return false
        }
        await load()
        return true
    }

    // MARK: Helpers

    nonisolated static func handle(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while text.hasPrefix("@") { text.removeFirst() }
        if let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
        return text
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? SharedRoomError { return error.message }
        if isConnection(error) { return "Couldn’t reach Totality’s server. Check your connection and try again." }
        return "Something went wrong. Try again."
    }
}
