import CoreGraphics
import Foundation
import Observation
import TotalityCore
#if DEBUG
import TotalityUI
#endif

/// Social on this device: the two feeds, profiles, and what the person does. Public things go to
/// `SocialServer`; Friends and Close-friends things go to `PrivatePosts`, end-to-end encrypted. Posting,
/// deleting and unfollowing happen only from the person's own press on a button (non-negotiable 6).
@MainActor
@Observable
public final class SocialModel {
    public enum Phase: Equatable {
        case loading
        case ready
        /// Showing what was loaded before, with a note.
        case offline
        case failed(String)
        case unavailable(String)
    }

    public enum Feed: String, CaseIterable, Identifiable {
        case forYou, following
        public var id: String { rawValue }
        public var name: String { self == .forYou ? "For You" : "Following" }
    }

    public private(set) var alertRevision = 0

    // The sealed copy of the feeds (GAP-68); see SocialModel+Saved. The app sets both of these.
    @ObservationIgnored public var snapshotStore: SavedSnapshotStore?
    @ObservationIgnored public var accountID: String?
    /// Goes up when the content closes, so nothing late is read or written.
    @ObservationIgnored var savedTurn = 0
    @ObservationIgnored var restoringSaved: Task<Void, Never>?
    @ObservationIgnored var savingSaved: Task<Void, Never>?
    @ObservationIgnored var erasingSaved: Task<Void, Never>?
    @ObservationIgnored var keepingThumbnail: Task<Void, Never>?
    @ObservationIgnored var savedRecheck: Task<Void, Never>?
    /// What the file holds, or is about to.
    @ObservationIgnored var savedCopy: SocialSnapshot?
    @ObservationIgnored var savedIsRead = false
    @ObservationIgnored var savedNeedsSaving = false
    @ObservationIgnored var savedLostAccess = false
    @ObservationIgnored var droppedPictures: Set<String> = []
    /// The saved feed is still the one on screen, and whether the reader has seen it.
    @ObservationIgnored var savedShowing = false
    /// Something newer is waiting behind the saved feed.
    public internal(set) var newPostsWaiting = false
    @ObservationIgnored var readerLooking = false
    /// Posts that are only the saved copy: to read, and nothing else.
    public internal(set) var savedOnly: Set<UUID> = []
    // What was approved here and hasn't reached anyone yet; see SocialModel+Outbox.
    var waiting: [WaitingSocial] = []
    /// Words that were refused or cancelled, kept to be written again: comments by post, and one post.
    var returnedComments: [UUID: String] = [:]
    var returnedPosts: [ReturnedPost] = []
    var sendingWaiting: UUID?
    @ObservationIgnored var drainingWaiting = false
    @ObservationIgnored var writingWaiting: Task<Void, any Error>?
    @ObservationIgnored var waitingIsRead = false
    @ObservationIgnored var waitingOwner: String?
    @ObservationIgnored public var isNetworkDown: () -> Bool = { Outbox.shared.isOffline }
    public internal(set) var phase: Phase = .loading
    private var restoredHomeCopy: SocialHomeCopy?
    private var restoredPicture: CGImage?

    public func restoreHomeCopy(_ copy: SocialHomeCopy?) {
        guard phase == .loading, following.isEmpty else { return }
        restoredHomeCopy = copy
        restoredPicture = copy?.picture.flatMap { PhotoDecode.image($0) }
    }

    func homeImage(for copy: SocialHomeCopy?) -> CGImage? {
        guard let copy, copy.id == restoredHomeCopy?.id, copy.path == restoredHomeCopy?.path else { return nil }
        return restoredPicture
    }

    var visibleHomeCopy: SocialHomeCopy? {
        guard phase == .loading, following.isEmpty else { return nil }
        return restoredHomeCopy
    }

    func matchingHomeCopy(for post: SocialPost) -> SocialHomeCopy? {
        guard let copy = restoredHomeCopy, copy.id == post.id, copy.author == post.author,
              copy.path == post.photos.first?.path, post.audience == .everyone, post.room == nil,
              post.bluesky == nil, !post.media.contains(where: { $0.isSealed }) else { return nil }
        return copy
    }

    func keepHomePicture(_ data: Data, image: CGImage, for post: SocialPost) async {
        guard let path = post.photos.first?.path,
              SocialHomeCopy(post, avatar: nil, picture: nil) != nil else { return }
        let picture = await SocialHomeCopy.pictureData(data)
        guard !Task.isCancelled, let picture,
              let current = SocialTileLogic.recent(following, me: me, count: 1).first,
              current.id == post.id, current.author == post.author, current.photos.first?.path == path,
              let copy = SocialHomeCopy(current, avatar: photos[current.author], picture: picture) else { return }
        restoredHomeCopy = copy
        restoredPicture = image
    }

    public var homeCopy: SocialHomeCopy? {
        guard phase == .ready || phase == .offline else { return savedShowing ? restoredHomeCopy : visibleHomeCopy }
        guard let post = SocialTileLogic.recent(following, me: me, count: 1).first else { return nil }
        let cached = matchingHomeCopy(for: post)
        let picture = cached?.picture ?? post.photos.first.flatMap { mediaCache[$0.path] }
        return SocialHomeCopy(post, avatar: photos[post.author] ?? cached?.avatar, picture: picture)
    }
    /// How many loads of the feeds are running. An empty list is only "nothing here" once this is zero.
    private var loadingCount = 0
    public var isLoading: Bool { loadingCount > 0 }
    var usesHomeSample = false
    /// People to offer on Find people before a search.
    var suggestedPeople: [SocialProfile] = []
    #if DEBUG
    var debugPage: String?
    var sampleScreen: String?
    var samplePosts: [String: [SocialPost]] = [:]
    var samplePeople: [SocialPerson] = []
    var sampleProfiles: [String: SocialProfile] = [:]
    func seedSampleRelationships(following: Set<String>) {
        closeFriends = ["dana_w"]
        followingSet = following
        followRequests = Array(sampleRequests.keys)
    }
    var sampleRequests: [String: UUID] = [:]
    var sampleSubscriptions: Set<String> = []
    #endif
    /// Whether the server keeps earlier words. Edit stays hidden for a public post until it does.
    var keepsPostVersions = false
    private var loading: Task<RefreshOutcome, Never>?
    private var lastFeedLoad: ContinuousClock.Instant?
    private let feedNow: @MainActor () -> ContinuousClock.Instant
    var publishingCount = 0
    /// Whether `saved` has been fetched at least once, so an empty Saved tab isn't shown while it's still coming.
    public internal(set) var savedLoaded = false
    /// Saved Bluesky posts while their switch is off: only their addresses on bsky.app.
    public internal(set) var savedFromBluesky: [URL] = []
    /// Each profile's first page as last fetched, kept in memory only so a profile opens at once and refreshes
    /// behind it. Friends and Close-friends posts are in it, so it is never written to disk.
    private var profileCache: [String: [SocialPost]] = [:]
    /// Those profiles, longest unopened first. Only the last few dozen are kept.
    private var profileOrder: [String] = []
    static let keptProfiles = 40

    private func keepProfile(_ page: [SocialPost], of username: String) {
        let name = username.lowercased()
        profileCache[name] = page
        profileOrder.removeAll { $0 == name }
        profileOrder.append(name)
        if profileOrder.count > Self.keptProfiles { profileCache[profileOrder.removeFirst()] = nil }
    }

    /// The empty text shows only when loading has finished and found nothing, never while it's still coming.
    public static func showsEmpty(loaded: Bool, count: Int) -> Bool { loaded && count == 0 }

    public func cachedPosts(by username: String) -> [SocialPost]? { profileCache[username.lowercased()] }
    public var feed: Feed = .forYou {
        didSet { if feed != oldValue { updateSaved() } }
    }
    public internal(set) var forYou: [SocialPost] = [] {
        didSet {
            if forYou.map(\.id) != oldValue.map(\.id) { alertRevision += 1 }
            if forYou != oldValue { updateSaved() }
        }
    }
    public internal(set) var following: [SocialPost] = [] {
        didSet {
            if following.map(\.id) != oldValue.map(\.id) { alertRevision += 1 }
            if following != oldValue { updateSaved() }
        }
    }
    public internal(set) var tags: [String] = []
    /// Why each suggested person is there, by username, when this phone already knows.
    public internal(set) var suggestionReasons: [String: String] = [:]
    /// A group you share with someone, set by the app from the groups already on this phone.
    @ObservationIgnored public var sharedGroupName: (@MainActor (String) -> String?)?
    public static let inPeopleLine = "In your People"
    /// Posts per tag over the server's last 30 days, for the tags it counts.
    var tagCounts: [String: Int] = [:]
    public var tag: String? {
        didSet {
            if tag != oldValue {
                showNewPosts()
                Task { await loadForYou() }
            }
        }
    }
    /// Counts each tap on a #tag, so the screen showing can leave whatever is open and go to that tag's posts.
    public private(set) var tagRequests = 0
    public internal(set) var me: String? {
        didSet { if me != oldValue { alertRevision += 1 } }
    }
    /// A short note after something didn't go through, shown over the screen.
    public var notice: String?
    /// Whether Friends and Close-friends posts can be read and made right now, and why not.
    public var privateReason: String? {
        guard let privatePosts else { return "Friends and Close-friends posts need Messages, which isn't on this device." }
        return privatePosts.unavailableReason
    }
    public private(set) var closeFriends: Set<String> = []
    /// The last read of the Friends and Close-friends posts didn't work.
    public internal(set) var friendsFailed = false
    public static let friendsFailedLine = "Friends posts couldn't load"
    /// Posts already copied to the Reader from this device, so a second tap doesn't make a second note.
    private var readerReceipts: [String: String] = [:]
    private var readerReceiptOwner: String?
    private var readerSaveSession = UUID()
    private var savingToReader: Set<UUID> = []
    public private(set) var friends: Set<String> = []
    /// People you blocked in this session. Their posts get no Share button.
    public private(set) var blockedAuthors: Set<String> = [] {
        didSet { if blockedAuthors != oldValue { alertRevision += 1 } }
    }
    /// Friends and Close-friends posts you saved. They live in encrypted rooms, so the save is only the post's ID,
    /// kept on this phone: it is never sent to the server.
    public internal(set) var savedPrivate: Set<UUID> = []
    /// Who you follow, for the Following feed and for which rooms' invites to accept.
    private(set) var outgoingRequests: Set<String> = []
    public private(set) var followingSet: Set<String> = [] {
        didSet { if followingSet != oldValue { alertRevision += 1 } }
    }
    /// People you follow and muted. The server leaves their public posts out; their Friends posts and
    /// stories come from encrypted rooms, so those are left out here.
    private(set) var mutedAuthors: Set<String> = []
    public var requestedProfile: String?
    /// Someone whose stories to play, asked for by a ringed photo outside the story row.
    public var requestedStories: String?
    public var backgroundStore: (any ProfileBackgroundStore)?
    public var requestsStoryComposer = false
    /// A post asked for from outside Social, such as a task's link back to where it came from.
    public var requestedPost: UUID?
    /// Exact comment or reply to reveal inside `requestedPost` when opened from an alert.
    public var requestedComment: UUID?
    /// Exact requesting username to select when opening follow requests from an alert.
    public var requestedFollowRequest: String?
    /// Exact shared feed room to open when a Messages alert turns out to be a Social share.
    public var requestedSharedRoom: String?
    /// Active shared-room filter displayed on Social's feed when a shared-feed alert had no specific event ID.
    public var activeSharedRoom: String?
    /// Optional lookup injected by the app to check whether a shared feed room exists locally.
    @ObservationIgnored public var sharedRoomLookup: (@MainActor (String) -> Bool)?
    /// Optional guard letting `AlertOpening` drop stale selections if a request was replaced mid-await.
    @ObservationIgnored public var isRequestCurrent: (@MainActor (UUID) -> Bool)?
    /// Cancels any active alert request when the person navigates manually inside Social.
    @ObservationIgnored public var onManualNavigation: (@MainActor () -> Void)?
    /// Cached comments keyed by post ID so comment/reply alerts know when the exact comment has arrived.
    public private(set) var cachedCommentsByPost: [UUID: [SocialComment]] = [:]
    public func setCachedComments(_ comments: [SocialComment], for postID: UUID) {
        let previous = cachedCommentsByPost[postID] ?? []
        cachedCommentsByPost[postID] = comments
        if previous.map(\.id) != comments.map(\.id) { alertRevision += 1 }
    }

    /// True when this model already holds usable posts in an authorized private feed room matching `room`.
    /// Empty timelines never qualify as ready so alerts wait until real room data arrives.
    public func hasSharedRoom(_ room: String) -> Bool {
        guard !room.isEmpty else { return false }
        if let timeline = privatePosts?.timelines[room], !timeline.posts.isEmpty { return true }
        return following.contains { $0.room == room } || forYou.contains { $0.room == room }
    }
    public var requestedPublicPost: UUID?
    public var requestedSearchPost: UUID?
    var requestedSharedPost: SharedContentLink.Shared?
    var stagedSharedPost: (post: SocialPost, revision: [UUID])?
    var openedSharedPost: SocialPost?
    public private(set) var sharedAudienceRevision = UUID()
    var photoCopyStates: [UUID: [String: PhotoCopyState]] = [:]

    func invalidateSharedAudience() {
        sharedAudienceRevision = UUID()
        stagedSharedPost = nil
        openedSharedPost = nil
    }

    /// A screen the home tile asked for: the composer or Search.
    public var homeRequest: HomeRequest?
    public enum HomeRequest: Equatable { case compose, search, followRequests, post(UUID) }
    /// Words Ask drafted, waiting for the composer or a post's reply field. Only the person posts them.
    var askPost: (text: String, audience: Audience)?
    var askReply: (post: UUID, text: String)?

    public func composeForAsk(_ text: String, audience: Audience) {
        askPost = (text, audience)
        homeRequest = .compose
    }

    public func replyForAsk(_ text: String, to post: UUID) {
        askReply = (post, text)
        homeRequest = .post(post)
    }
    /// A post another module started, such as a hike, which the composer opens with (issue 240). The app
    /// sets it with `homeRequest = .compose`; the composer takes it and clears it.
    public var draft: PostDraft?
    private(set) var composerSource: ContentRef?

    func takeComposerDraft() -> PostDraft? {
        guard let draft else { return nil }
        self.draft = nil
        composerSource = draft.source
        return draft
    }

    func clearComposerDraft() {
        if notice == composerDraftNotice { notice = nil }
        draft = nil
        composerSource = nil
    }

    var composerDraftNotice: String? {
        composerSource.map { "Draft from “\($0.preview.title)”" }
    }

    // Connections to the other modules (issue 149 §7), set by the app through the registry, so Social
    // imports none of them.
    /// Turns a post into a task.
    public var taskMaker: (any TaskMaker)?
    /// Keeps a copy of a post in the Reader, sealed there like any note.
    public var receiver: (any ContentReceiver)?
    @ObservationIgnored public var onOpenInReader: ((ContentRef) -> Void)?
    /// Opens the share sheet for a post: the app shows Messages' picker with it (issue 149, share to chat).
    public var onShare: (@MainActor (ShareRequest) -> Void)?
    /// Opens your chat with someone in Messages.
    public var onListenToArticle: (@MainActor (SocialPost) -> Void)?
    /// Opens the doc an article was published from.
    @ObservationIgnored public var onUpdateArticle: (@MainActor (SocialPost) -> Void)?
    var interruptedPost: (title: String, body: String, audience: Audience, attachments: [Attachment])?
    public var onWriteArticle: (@MainActor () -> Void)?
    @ObservationIgnored public var readerAttachments: (any ReaderAttachmentSource)?
    public var onStoryReaction: (@MainActor (String) -> Void)?
    public var onMessage: (@MainActor (String) -> Void)?
    /// Opens the editor for your photo, name, bio and links, which Account owns.
    public var onEditProfile: (@MainActor () -> Void)?
    /// Opens Account's Share profile screen.
    public var onShareProfile: (@MainActor () -> Void)?
    /// Goes up when your profile changed somewhere else, so an open profile screen loads it again.
    public private(set) var profileRevision = 0
    public func profileChanged() { profileRevision += 1 }
    /// Keeps a private card for someone in Contacts. Only their handle and shown name go over.
    public var contactMaker: (any ContactMaker)?
    /// Wakes these people's phones after a public like, comment or follow, so their notifications come
    /// soon (issue 232). Usernames only; their phones ask Social what happened.
    public var onActivity: (@MainActor ([String]) -> Void)?
    /// Everyone blocked here or in Messages, for the Blocked people list.
    public var blockList: (any BlockList)?
    /// Your own Social settings, once loaded.
    public private(set) var settings = SocialSettings()
    /// People waiting for you to approve their follow, while your account is private.
    public private(set) var followRequests: [String] = [] {
        didSet { if followRequests != oldValue { alertRevision += 1 } }
    }
    /// Your saved public posts, newest first.
    public internal(set) var saved: [SocialPost] = [] {
        didSet {
            if saved.map(\.id) != oldValue.map(\.id) { alertRevision += 1 }
            if saved != oldValue { updateSaved() }
        }
    }

    let server: any SocialServer
    let privatePosts: PrivatePosts?
    let profiles: (any ProfileDirectory)?
    public internal(set) var photos: [String: Data] = [:]
    var openPostScreens: Set<UUID> = []
    /// False while a post is open: it has its comment field where the app's bottom bar would be.
    public var showsListNavigation: Bool { openPostScreens.isEmpty }
    var privateFeed: [SocialPost] = []
    /// Live stories: public ones from the server and encrypted ones from the rooms, each marked viewed or not.
    public internal(set) var stories: [SocialStory] = []
    var privateStories: [SocialStory] = []
    /// Stories just published from this device whose server/Matrix refetch hasn't returned them yet.
    var pendingStories: [UUID: SocialStory] = [:]
    /// Where each story shared from this device stands among your own (`SocialStory.order`).
    var storyPlaces: [UUID: Date] = [:]
    /// Videos opened for playing, written to this app's own caches, a few at a time (`VideoFiles`).
    @ObservationIgnored let videoFiles = VideoFiles()
    /// What For You has put on screen and hasn't told the server about yet.
    private var shown: Set<UUID> = []
    private var seenThisSession: Set<UUID> = []
    var deletedPostIDs: Set<UUID> = [] {
        didSet { if deletedPostIDs != oldValue { alertRevision += 1 } }
    }
    var deletingPostIDs: Set<UUID> = []
    /// Opened photos and clips by path, a few at a time, so scrolling back doesn't fetch them again. Kept
    /// only in memory and dropped when the account changes.
    @ObservationIgnored private var mediaCache: [String: Data] = [:]
    @ObservationIgnored private var mediaOrder: [String] = []
    static let mediaCacheSize = 40

    /// Where this device remembers each account's Close friends, so the list shows at once after the app
    /// opens, before Messages has loaded the room it lives in. Usernames only, kept on this device.
    let remembered: UserDefaults

    // Bluesky in For you (issue 303). Read straight from Bluesky on this iPhone; see SocialModel+Bluesky.
    @ObservationIgnored var blueskyClient = BlueskyClient()
    /// Your switch. On by default in the app (owner, 2026-12-06: "start on"); off in tests and previews,
    /// which never reach Bluesky.
    public internal(set) var showBluesky: Bool {
        didSet { if showBluesky != oldValue { alertRevision += 1 } }
    }
    /// Totality's switch for everyone, read from the website.
    public var blueskyAllowed: Bool { blueskyAvailability.allows(at: .now) }
    var blueskyAvailability = BlueskyAvailability() {
        didSet { if showBluesky && oldValue.allows(at: .now) != blueskyAllowed { alertRevision += 1 } }
    }
    @ObservationIgnored var blueskySwitchLoad: BlueskyHTTP.Load = { try await BlueskyHTTP.load($0) }
    @ObservationIgnored var blueskySwitchTask: Task<Bool, Never>?
    @ObservationIgnored var blueskyExpiryTask: Task<Void, Never>?
    @ObservationIgnored var blueskyRecheckTask: Task<Void, Never>?
    @ObservationIgnored var blueskyActivity: (@MainActor (String) async throws -> BlueskyActivity)?
    var blueskyPhotoHandles: Set<String> = []
    public internal(set) var blueskyPosts: [SocialPost] = [] {
        didSet {
            if blueskyPosts.map(\.id) != oldValue.map(\.id) { alertRevision += 1 }
            if blueskyPosts != oldValue { updateSaved() }
        }
    }
    /// Your Bluesky timeline's original posts, for Following, once you've connected.
    public internal(set) var blueskyFollowing: [SocialPost] = [] {
        didSet {
            if blueskyFollowing.map(\.id) != oldValue.map(\.id) { alertRevision += 1 }
            if blueskyFollowing != oldValue { updateSaved() }
        }
    }
    /// "Bluesky posts can't load right now. Showing Totality posts."
    public internal(set) var blueskyProblem: String?
    var blueskyHiddenSet: Set<String> = []
    @ObservationIgnored var blueskyRecords: [String: BlueskyRecords] = [:]
    /// The post whose like, reply or repost asked you to connect Bluesky first (mockup screen 4).
    public var blueskyConnectFor: SocialPost?
    public var blueskyFailure: BlueskyFailure?
    /// Your Bluesky sign-in on this iPhone, one per Totality account. Made once Social knows who you are.
    public internal(set) var blueskyAccount: BlueskyAccount?
    @ObservationIgnored var blueskySessionStore: (String) -> any BlueskySessionStore = { KeychainBlueskySessionStore(totalityAccount: $0) }
    public var blueskyHandle: String? { blueskyAccount?.session?.handle }
    public var blueskyConnected: Bool { blueskyAccount?.session != nil }

    public init(server: any SocialServer, privateRooms: (any SharedRooms)? = nil, profiles: (any ProfileDirectory)? = nil,
                remembered: UserDefaults? = nil, feedNow: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
                blueskyActivity: (@MainActor (String) async throws -> BlueskyActivity)? = nil) {
        // The app passes its own defaults; anything else (tests, previews) remembers only for this model.
        self.remembered = remembered ?? UserDefaults(suiteName: "social.unsaved." + UUID().uuidString) ?? .standard
        showBluesky = remembered.map { $0.object(forKey: Self.showBlueskyKey) as? Bool ?? true } ?? false
        self.server = server
        self.blueskyActivity = blueskyActivity
        privatePosts = privateRooms.map(PrivatePosts.init)
        self.profiles = profiles
        self.feedNow = feedNow
        privatePosts?.onChange = { [weak self] in self?.alertRevision += 1 }
        feedRefresher.add("feed") { [weak self] in
            await self?.load(excludingShown: false) ?? .done
        }
        // Only a pull brings in what waited behind the saved feed.
        feedRefresher.add("new posts", onlyWhenPulled: true) { [weak self] in
            self?.showNewPosts()
            return .done
        }
        savedRefresher.add("saved posts") { [weak self] in
            await self?.reloadSaved(reportNotice: false) ?? .done
        }
    }

    let feedRefresher = Refresher()
    let savedRefresher = Refresher()

    // MARK: Loading

    public func refreshForHome() async {
        guard !isLoading, publishingCount == 0,
              lastFeedLoad.map({ $0.duration(to: feedNow()) >= AppRefresh.interval(for: .social) }) != false else { return }
        await load(excludingShown: true)
    }

    public func load() async { _ = await load(excludingShown: false) }

    /// Everyone someone follows, however many: the server gives 200 at a time.
    func everyoneFollowed(by username: String) async throws -> [SocialPerson] {
        let size = 200
        var found: [SocialPerson] = []
        var seen: Set<String> = []
        while true {
            let page = try await server.people(of: username, followers: false, query: nil, after: found.last.map(PeopleCursor.init), limit: size)
            let fresh = page.filter { seen.insert($0.username).inserted }
            found += fresh
            if page.count < size || fresh.isEmpty { return found }
        }
    }

    @discardableResult
    private func load(excludingShown: Bool) async -> RefreshOutcome {
        #if DEBUG
        if usesHomeSample { return .done }
        #endif
        // Whoever asks while a load is running waits for that one. It runs on its own, so closing Social
        // partway doesn't stop it and leave the next visit with nothing.
        if let loading { return await loading.value }
        await restoreSaved()
        if let loading { return await loading.value }
        let task = Task { await loadFeeds(excludingShown: excludingShown) }
        loading = task
        defer { loading = nil }
        return await task.value
    }

    private func loadFeeds(excludingShown: Bool) async -> RefreshOutcome {
        lastFeedLoad = feedNow()
        loadingCount += 1
        defer {
            loadingCount -= 1
        }
        if forYou.isEmpty && following.isEmpty { phase = .loading }
        let outcome: RefreshOutcome
        do {
            let me = try await server.me()
            // Someone else signed in since the last load: nothing of the last account's may stay on screen.
            if let old = self.me ?? savedCopy?.username, old != me { forgetAccount() }
            self.me = me
            if blueskyAccount == nil { blueskyAccount = BlueskyAccount(store: blueskySessionStore(me)) }
            if closeFriends.isEmpty { closeFriends = rememberedCloseFriends(of: me) }
            loadReaderReceipts(for: me)
            savedPrivate.formUnion(rememberedPrivateSaves(of: me))
            let followed = try await everyoneFollowed(by: me)
            followingSet = Set(followed.map(\.username))
            mutedAuthors = Set(followed.filter(\.muted).map { $0.username.lowercased() })
            if !savedOnly.isEmpty {
                let known = Set((followingSet + [me]).map { $0.lowercased() })
                privateFeed.removeAll { savedOnly.contains($0.id) && !known.contains($0.author.lowercased()) }
            }
            tags = (try? await server.topTags()) ?? tags
            settings = (try? await server.settings()) ?? settings
            if settings.privateAccount { followRequests = (try? await server.followRequests()) ?? followRequests }
            async let bluesky: Void = loadBluesky()
            let forYouOutcome = await loadForYou(excludingShown: excludingShown)
            try await loadFollowing(forHome: excludingShown)
            outcome = forYouOutcome
            await bluesky
            switch outcome {
            case .done: phase = .ready
            case .offline: phase = forYou.isEmpty && following.isEmpty ? .failed("You’re offline") : .offline
            case .failed(let message): phase = .failed(message)
            }
            if outcome == .done {
                if !readerLooking { showNewPosts() }
                recheckSaved()
            }
            applyWaiting()
            if outcome == .done { await drainWaiting() }
            if !excludingShown { await removeLeftoverMedia() }
        } catch where error.isStop {
            // What was showing stays.
            phase = forYou.isEmpty && following.isEmpty ? .failed("Social didn't open. Pull down to try again.") : .ready
            return .done
        } catch let error as SocialError {
            outcome = Self.refreshFailure(error)
            switch error {
            case .offline: phase = forYou.isEmpty && following.isEmpty ? .failed("You’re offline") : .offline
            case .signedOut:
                forgetAccount()
                phase = .unavailable(error.message)
            default: phase = .failed(error.message)
            }
        } catch {
            let message = "Social didn't open. Pull down to try again."
            phase = .failed(message)
            outcome = .failed(message)
        }
        await loadPhotos()
        return outcome
    }

    /// Drops everything that was the signed-in account's: its feeds, its private posts, its lists of
    /// friends and follows, its settings and what For You has shown it.
    func clearPostActions() {
        interruptedPost = nil
        setAsideTimer?.cancel()
        setAside = nil
        postUndoTimer?.cancel()
        postUndo = nil
    }

    func forgetAccount() {
        clearPostActions()
        eraseSaved()
        friendsFailed = false
        savedOnly = []
        clearWaiting()
        restoredHomeCopy = nil
        restoredPicture = nil
        mediaCache = [:]
        photoCopyStates = [:]
        mediaOrder = []
        videoFiles.clear()
        stories = []
        privateStories = []
        pendingStories = [:]
        storyPlaces = [:]
        me = nil
        forYou = []
        following = []
        privateFeed = []
        shown = []
        seenThisSession = []
        deletedPostIDs = []
        deletingPostIDs = []
        friends = []
        closeFriends = []
        readerReceipts = [:]
        readerReceiptOwner = nil
        readerSaveSession = UUID()
        savingToReader = []
        clearComposerDraft()
        opened = [:]
        if !cachedCommentsByPost.isEmpty {
            cachedCommentsByPost = [:]
            alertRevision += 1
        }
        savedPrivate = []
        blockedAuthors = []
        mutedAuthors = []
        outgoingRequests = []
        followingSet = []
        followRequests = []
        saved = []
        savedLoaded = false
        profileCache = [:]
        profileOrder = []
        settings = SocialSettings()
        photos = [:]
        requestedProfile = nil
        requestedPost = nil
        requestedComment = nil
        requestedFollowRequest = nil
        requestedPublicPost = nil
        requestedSearchPost = nil
        requestedSharedPost = nil
        stagedSharedPost = nil
        openedSharedPost = nil
        invalidateSharedAudience()
        notice = nil
        forgetBlueskyAccount()
    }

    @discardableResult
    func loadForYou(excludingShown: Bool = false) async -> RefreshOutcome {
        await commitNotInterested()
        loadingCount += 1
        defer { loadingCount -= 1 }
        do {
            let posts = try await server.forYou(tag: tag)
            if holdsNewPosts, tag == nil {
                noteWaiting(posts, beyond: forYou)
                forYou = held(forYou, fresh: posts) { !mutedAuthors.contains($0.author.lowercased()) }
            } else {
                savedOnly.subtract(posts.map(\.id))
                forYou = excludingShown ? posts.filter { !seenThisSession.contains($0.id) } : posts
            }
            return .done
        } catch {
            if case .ready = phase, loading == nil, !feedRefresher.isRefreshing, !error.isStop { notice = (error as? SocialError)?.message }
            return Self.refreshFailure(error)
        }
    }

    func loadFollowing(forHome: Bool = false) async throws {
        let publicPosts = try await server.following(before: nil)
        do {
            try await loadPrivate(reconcileMembership: !forHome)
            friendsFailed = false
        } catch {
            // Said on the feed with Try again, without how it works inside.
            if !error.isStop { friendsFailed = true }
        }
        let encryptedPosts = privateFeed.filter { !mutedAuthors.contains($0.author.lowercased()) }
        let fresh = (publicPosts + encryptedPosts).sorted { $0.feedDate > $1.feedDate }.map { post in
            var post = post
            guard post.audience != .everyone, savedPrivate.contains(post.id) else { return post }
            post.saved = true
            return post
        }
        // Friends posts still only saved stay as they are until their room has been read.
        savedOnly.subtract(publicPosts.map(\.id))
        if holdsNewPosts {
            let known = Set((followingSet + [me].compactMap { $0 }).map { $0.lowercased() })
            noteWaiting(fresh, beyond: following)
            following = held(following, fresh: fresh) { post in
                // A Friends post its room no longer has is gone, and a repost can't be checked.
                post.audience == .everyone && post.repostedBy == nil && known.contains(post.author.lowercased())
                    && !mutedAuthors.contains(post.author.lowercased())
            }
        } else {
            following = fresh
        }
        if !forHome { await loadStories() }
    }

    /// Reads the encrypted rooms this person is in: their own, and those of people they follow who let
    /// them in. Nothing here is fetched beyond that membership. Does nothing when Messages can't connect.
    private func loadPrivate(reconcileMembership: Bool = true) async throws {
        guard let privatePosts, privatePosts.unavailableReason == nil, let me else { return }
        let timelines = try await privatePosts.refresh(following: followingSet, acceptInvites: reconcileMembership)
        // Matrix may not have synced its rooms yet, so none come back. That isn't "no posts": the last good
        // Friends posts stay until rooms say otherwise, or Home's tile would empty a minute after it filled.
        // Only those of someone you no longer follow go.
        if timelines.isEmpty, (!privateFeed.isEmpty || !privateStories.isEmpty) {
            let known = Set((followingSet + [me]).map { $0.lowercased() })
            privateFeed.removeAll { !known.contains($0.author.lowercased()) || (savedOnly.contains($0.id) && !mayStillRead($0, as: me)) }
            privateStories.removeAll { !known.contains($0.author.lowercased()) }
            return
        }
        let read = timelines.flatMap(\.posts)
        let rooms = Set(timelines.map(\.room))
        // A saved post whose room wasn't read this time stays, as long as this person is still let in.
        let unread = privateFeed.filter {
            savedOnly.contains($0.id) && !rooms.contains($0.room ?? "") && followingSet.contains($0.author) && mayStillRead($0, as: me)
        }
        savedOnly.subtract(read.map(\.id))
        privateFeed = read + unread
        privateStories = timelines.flatMap(\.stories)
        guard reconcileMembership else { return }
        friends = Set(try await server.friends())
        // A room that hasn't loaded yet leaves the list as it was, rather than emptying it.
        if case let found?? = try? await privatePosts.members(.closeFriends) { closeFriends = found; remember(closeFriends: found) }
        // Your Friends room follows who your friends are now. Anyone no longer one stops getting new posts.
        if timelines.contains(where: { $0.owner == me && $0.audience == .friends }) {
            try? await privatePosts.setMembers(friends, of: .friends)
        }
    }

    /// The server has answered for a saved post, or says it's no longer this person's to see.
    func checked(_ post: SocialPost) {
        update(post.id) { shown in
            let reposter = shown.repostedBy
            shown = post
            shown.repostedBy = reposter
        }
    }

    func gone(_ id: UUID) {
        forYou.removeAll { $0.id == id }
        following.removeAll { $0.id == id }
        saved.removeAll { $0.id == id }
        opened[id] = nil
    }

    /// Opens a #tag's page: For You filtered to it. Whatever is open, a post or a profile, gives way (the home
    /// view watches `tagRequests`).
    public func showTag(_ name: String) {
        feed = .forYou
        tag = name.lowercased()
        tagRequests += 1
    }

    public func refresh() async {
        await commitNotInterested()
        showNewPosts()
        await load()
    }

    private func loadPhotos() async {
        guard let profiles else { return }
        let people = Set((forYou + following).map(\.author) + [me].compactMap { $0 })
        if let found = try? await profiles.profiles(of: Array(people), photos: [:]) {
            for (name, profile) in found { if let photo = profile.photo { photos[name] = photo } }
        }
    }

    /// Faces for people named on screen who wrote none of the feed, such as commenters.
    func loadFaces(of names: [String]) async {
        let wanted = Set(names).filter { photos[$0] == nil }
        guard !wanted.isEmpty, let profiles, let found = try? await profiles.profiles(of: Array(wanted), photos: [:]) else { return }
        for (name, profile) in found { if let photo = profile.photo { photos[name] = photo } }
    }

    public var posts: [SocialPost] { feed == .forYou ? mixedForYou : mixedFollowing }

    /// The home tile: the newest from people you follow, else what For You has. Nil until Social has
    /// loaded, so the tile never claims it's empty while it's loading.
    public var glance: ModuleGlance? {
        if let copy = visibleHomeCopy { return ModuleGlance(lines: [copy.headline]) }
        guard phase == .ready || phase == .offline || savedShowing else { return nil }
        let source = following.filter { $0.author != me }.isEmpty ? forYou : following.filter { $0.author != me }
        guard !source.isEmpty else { return ModuleGlance(lines: ["Nothing new yet"], isQuiet: true) }
        return ModuleGlance(lines: source.prefix(4).map { "\(Handle.display($0.author)): \($0.headline)" })
    }

    /// For You never shows a post twice: what's been on screen is told to the server in batches.
    public func didShow(_ post: SocialPost) {
        guard post.audience == .everyone, post.bluesky == nil, feed == .forYou else { return }
        seenThisSession.insert(post.id)
        shown.insert(post.id)
    }

    public func flushShown() async {
        let batch = Array(shown)
        shown = []
        guard !batch.isEmpty else { return }
        try? await server.markSeen(batch, notInterested: false)
    }

    /// A post taken away as not interesting, held for a few seconds so it can be put back.
    private(set) var setAside: (post: SocialPost, index: Int?, token: UUID)?
    private var setAsideTimer: Task<Void, Never>?
    nonisolated static var undoSeconds: Double { NoticeDuration.undo }

    public func notInterested(_ post: SocialPost) async {
        guard post.audience == .everyone, post.bluesky == nil, !lookingOnly(post.id) else { return }
        await commitNotInterested()
        let index = forYou.firstIndex { $0.id == post.id }
        forYou.removeAll { $0.id == post.id }
        let token = UUID()
        setAside = (post, index, token)
        setAsideTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            guard !Task.isCancelled, self?.setAside?.token == token else { return }
            await self?.commitNotInterested()
        }
    }

    /// Puts it back. The server was never told.
    func undoNotInterested() {
        guard let held = setAside else { return }
        setAside = nil
        setAsideTimer?.cancel()
        guard let index = held.index, !forYou.contains(where: { $0.id == held.post.id }),
              !blockedAuthors.contains(held.post.author.lowercased()), !mutedAuthors.contains(held.post.author.lowercased()) else { return }
        forYou.insert(held.post, at: min(index, forYou.count))
    }

    /// Tells the server, once the chance to undo has passed or the feed is about to be read again.
    func commitNotInterested() async {
        guard let held = setAside else { return }
        setAside = nil
        setAsideTimer = nil
        do { try await server.markSeen([held.post.id], notInterested: true) } catch { notice = (error as? SocialError)?.message }
    }

    /// Mute and Block from a post's own menu, where only the username is known.
    func muteAuthor(_ username: String) async -> Bool {
        do { return await setMuted(true, try await profile(username)) }
        catch { notice = Self.message(error); return false }
    }

    func blockAuthor(_ username: String) async -> Bool {
        do { return await setBlocked(true, try await profile(username)) }
        catch { notice = Self.message(error); return false }
    }

    // MARK: Posting

    /// Posts after the person pressed Post. Public goes to the server; the rest into their encrypted room.
    /// Media upload first: readable for a public post, sealed on this device for the other two, each with
    /// its own key, which goes only into the encrypted room post.
    public func publish(_ audience: Audience, title: String, body: String, attachments: [Attachment] = []) async -> Bool {
        guard await submitPost(audience, title: title, body: body, attachments: attachments) != nil else { return false }
        try? await loadFollowing()
        return true
    }

    private var pendingPostMedia: (id: UUID, author: String, media: [PostMedia])?

    /// Returns the acknowledged post so the composer can open it immediately.
    /// `mayWait` is for a press of Post: with no connection it is sealed here and sent once there is one.
    func submitPost(_ audience: Audience, title: String, body: String, attachments: [Attachment], submissionID: UUID? = nil,
                    mayWait: Bool = false) async -> SocialPost? {
        publishingCount += 1
        defer { publishingCount -= 1 }
        let date = Date()
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = PostLimits.problem(title: cleanTitle, body: cleanBody, hasMedia: !attachments.isEmpty) {
            notice = problem
            return nil
        }
        if mayWait, cantSend, snapshotStore != nil {
            return await queuePost(audience, title: cleanTitle, body: cleanBody, attachments: attachments, id: submissionID ?? UUID(), attempted: false)
        }
        guard let me else {
            notice = savedShowing ? savedRefusal : "Sign in again to post."
            return nil
        }
        let tags = PostTags.find(in: cleanTitle + " " + cleanBody)
        let previous = pendingPostMedia.flatMap { $0.id == submissionID && $0.author == me ? $0.media : nil }
        var media = previous ?? []
        var uploaded: [PostMedia] = []
        do {
            if audience.isEncrypted, privatePosts == nil || privateReason != nil { throw SocialError.failed(privateReason ?? "") }
            let filesToUpload = previous == nil ? attachments : []
            for item in filesToUpload {
                guard item.data.count <= MediaLimits.most(item.kind) - MediaLimits.sealOverhead else { throw SocialError.refused("That file is too big to post.") }
                var bytes = item.data
                var key: String?
                if audience.isEncrypted { (bytes, key) = try MediaSeal.seal(item.data) }
                let path = try await server.uploadMedia(bytes, contentType: audience.isEncrypted ? "application/octet-stream" : item.contentType)
                let stored = PostMedia(kind: item.kind, path: path, size: bytes.count, width: item.width, height: item.height,
                                       duration: item.duration, key: key, store: .totality, blur: await Self.blur(item))
                uploaded.append(stored)
                media.append(stored)
                if item.kind != .video { remember(item.data, at: path) }
            }
            if let problem = MediaLimits.problem(media, encrypted: audience.isEncrypted) { throw SocialError.refused(problem) }
            let title = cleanTitle.isEmpty ? nil : cleanTitle
            let id: UUID
            let room: String?
            switch audience {
            case .everyone:
                do {
                    if let submissionID {
                        id = try await server.publish(title: title, body: cleanBody, tags: tags, media: media, submissionID: submissionID)
                    } else {
                        id = try await server.publish(title: title, body: cleanBody, tags: tags, media: media)
                    }
                } catch let failure as SocialError where failure == .missingPostReceipt || failure == .postDeliveryUnknown {
                    guard !media.isEmpty, !Task.isCancelled,
                          let candidates = try? await server.posts(by: me, before: nil), self.me == me,
                          let recovered = candidates.first(where: {
                              $0.author == me && $0.audience == .everyone && $0.media.map(\.path) == media.map(\.path)
                          })
                    else { throw failure }
                    if pendingPostMedia?.id == submissionID { pendingPostMedia = nil }
                    remember([recovered])
                    return recovered
                }
                room = nil
            case .friends, .closeFriends:
                guard let privatePosts else { throw SocialError.failed(privateReason ?? "") }
                if audience == .friends { try await privatePosts.setMembers(Set(try await server.friends()), of: .friends) }
                let receipt = try await privatePosts.publishWithRoom(
                    audience, title: title, body: cleanBody, tags: tags, media: media, date: date,
                    submissionID: submissionID
                )
                id = receipt.id
                room = receipt.room
            }
            let post = SocialPost(id: id, author: me, audience: audience, title: title, body: cleanBody,
                                  tags: tags, date: date, room: room, media: media)
            if pendingPostMedia?.id == submissionID { pendingPostMedia = nil }
            showNewPosts()
            remember([post])
            return post
        } catch SocialError.postDeliveryUnknown, SharedRoomError.deliveryUnknown {
            if let submissionID, !media.isEmpty { pendingPostMedia = (submissionID, me, media) }
            notice = SocialError.postDeliveryUnknown.message
            return nil
        } catch SocialError.missingPostReceipt {
            // The server accepted this post, so its attachments must remain available.
            if let submissionID, !media.isEmpty { pendingPostMedia = (submissionID, me, media) }
            notice = SocialError.missingPostReceipt.message
            return nil
        } catch SocialError.offline where mayWait && snapshotStore != nil {
            await removeMedia(uploaded)
            return await queuePost(audience, title: cleanTitle, body: cleanBody, attachments: attachments, id: submissionID ?? UUID(), attempted: true)
        } catch {
            // Nothing half-posted stays on the server; what can't go now goes on a later load.
            await removeMedia(uploaded)
            notice = Self.message(error)
            return nil
        }
    }

    /// Sends a post that waited: the same ID, the same audience and the same words as were approved.
    func send(_ item: WaitingSocial, attachments: [Attachment]) async throws {
        var media: [PostMedia] = []
        do {
            for attachment in attachments {
                var bytes = attachment.data
                var key: String?
                if item.audience.isEncrypted { (bytes, key) = try MediaSeal.seal(bytes) }
                let path = try await server.uploadMedia(bytes, contentType: item.audience.isEncrypted ? "application/octet-stream" : attachment.contentType)
                media.append(PostMedia(kind: attachment.kind, path: path, size: bytes.count, width: attachment.width,
                                       height: attachment.height, duration: attachment.duration, key: key, store: .totality,
                                       blur: await Self.blur(attachment)))
            }
            if let problem = MediaLimits.problem(media, encrypted: item.audience.isEncrypted) { throw SocialError.refused(problem) }
            let title = item.title.isEmpty ? nil : item.title
            let tags = PostTags.find(in: item.title + " " + item.body)
            if item.audience == .everyone {
                _ = try await server.publish(title: title, body: item.body, tags: tags, media: media, submissionID: item.id)
            } else {
                guard let privatePosts else { throw SocialError.offline }
                if item.audience == .friends { try await privatePosts.setMembers(Set(try await server.friends()), of: .friends) }
                _ = try await privatePosts.publishWithRoom(item.audience, title: title, body: item.body, tags: tags, media: media,
                                                           date: item.date, submissionID: item.id)
            }
        } catch SocialError.missingPostReceipt {
            // The server has it. Its files stay.
        } catch {
            // After an unclear answer the post may be there, so its files stay.
            if error as? SocialError != .postDeliveryUnknown, error as? SharedRoomError != .deliveryUnknown { await removeMedia(media) }
            throw error
        }
    }

    func rememberWaiting(_ data: Data, at path: String) { remember(data, at: path) }

    public func articleSubscription(_ handle: String, subscribe: Bool? = nil) async throws -> Bool {
        #if DEBUG
        if usesHomeSample {
            if let subscribe {
                if subscribe { sampleSubscriptions.insert(handle) } else { sampleSubscriptions.remove(handle) }
            }
            return sampleSubscriptions.contains(handle)
        }
        #endif
        return try await server.articleSubscription(handle, subscribe: subscribe)
    }

    public func publishArticle(_ article: ArticleSubmission) async throws -> UUID {
        publishingCount += 1
        defer { publishingCount -= 1 }
        if let problem = article.problem { throw SocialError.refused(problem) }
        let audience = Audience(rawValue: article.audience.rawValue) ?? .everyone
        if audience.isEncrypted {
            guard article.markdown.utf8.count <= 32_000 else {
                throw SocialError.refused("Encrypted articles can contain up to 32 KB of Markdown.")
            }
            guard privatePosts != nil, privateReason == nil else {
                throw SocialError.refused(privateReason ?? "Encrypted publishing isn’t available on this device.")
            }
        }

        let cover = try article.draft.cover.map { try Attachment.photo($0) }
        var media: [PostMedia] = []
        do {
            if let cover {
                var bytes = cover.data
                var key: String?
                if audience.isEncrypted { (bytes, key) = try MediaSeal.seal(bytes) }
                let path = try await server.uploadMedia(bytes, contentType: audience.isEncrypted ? "application/octet-stream" : cover.contentType)
                media = [PostMedia(kind: .photo, path: path, size: bytes.count, width: cover.width, height: cover.height, key: key, store: .totality, blur: await Self.blur(cover))]
            }

            let tags = article.draft.normalizedTags ?? []
            let id: UUID
            if audience == .everyone {
                id = try await server.publishArticle(title: article.title, subtitle: article.draft.subtitle, body: article.markdown,
                                                     tags: tags, media: media, replacing: article.draft.publicationID,
                                                     group: article.draft.group?.page)
            } else {
                guard let privatePosts else { throw SocialError.refused("Encrypted publishing is unavailable.") }
                if audience == .friends { try await privatePosts.setMembers(Set(try await server.friends()), of: .friends) }
                id = try await privatePosts.publishArticle(audience, title: article.title, subtitle: article.draft.subtitle,
                    body: article.markdown, tags: tags, media: media, replacing: article.draft.publicationID)
            }
            try? await loadFollowing()
            return id
        } catch {
            await removeMedia(media)
            if case SocialError.offline = error { throw ArticleRefusal.offline }
            throw error
        }
    }

    public func unpublishArticle(_ id: UUID, audience: ArticleAudience) async throws {
        if audience == .everyone {
            try await server.unpublishArticle(id)
        } else {
            guard let privatePosts, let audience = Audience(rawValue: audience.rawValue) else {
                throw SocialError.refused("Encrypted publishing is unavailable.")
            }
            try await privatePosts.unpublishArticle(id, audience: audience)
        }
        try? await loadFollowing()
    }

    /// A post's photo or clip, ready to show: fetched from the bucket and, for an encrypted post, opened
    /// on this device with the key from its room post.
    public func mediaData(_ item: PostMedia) async throws -> Data {
        if item.store == .bluesky {
            try Task.checkCancellation()
            guard let turn = await blueskyAccess() else { throw Self.blueskyOff }
            if let found = mediaCache[item.path] { return found }
            guard let url = URL(string: item.path) else { throw SocialError.failed("That photo has a bad address.") }
            let data = try await blueskyClient.image(url)
            try requireBluesky(turn)
            remember(data, at: item.path)
            return data
        }
        if let found = mediaCache[item.path] { return found }
        #if DEBUG
        // A sample's pictures are drawn here, as Photos' and Home's are. Nothing is fetched.
        if usesHomeSample, let scene = DebugSampleAssets.sceneOverride(for: item.path) {
            if let drawn = DebugSampleAssets.picture(scene, side: 900) { return drawn }
        }
        #endif
        // A post still to be sent has its pictures here only.
        if item.path.hasPrefix("social.outbox."), let kept = await snapshotStore?.load(Data.self, key: item.path) { return kept }
        // Thumbnails of a saved post aren't kept in memory, so the full picture loads once it's live.
        if isSavedPicture(item), let small = await savedThumbnail(item) { return small }
        do {
            let stored = try await server.media(item)
            let data = try item.key.map { try MediaSeal.open(stored, key: $0) } ?? stored
            // Videos are too big to keep in memory; `videoFile` keeps them on disk instead.
            if item.kind != .video { remember(data, at: item.path) }
            keepThumbnail(data, of: item)
            return data
        } catch {
            if !error.isStop, let small = await savedThumbnail(item) { return small }
            throw error
        }
    }

    /// A video ready to play from a file: fetched, opened on this device if it was sealed, and written to
    /// this app's caches, where it stays only while it's one of the last few played and is cleared when
    /// the account changes.
    public func videoFile(_ item: PostMedia) async throws -> URL {
        guard item.kind == .video else { throw SocialError.failed("That isn't a video.") }
        if let found = videoFiles.file(for: item.path) { return found }
        let data = try await mediaData(item)
        return try videoFiles.keep(data, for: item.path)
    }

    private func remember(_ data: Data, at path: String) {
        if mediaCache[path] == nil { mediaOrder.append(path) }
        mediaCache[path] = data
        while mediaOrder.count > Self.mediaCacheSize { mediaCache[mediaOrder.removeFirst()] = nil }
    }

    // A published post can be retracted. Deletion waits so Undo preserves its ID, files and replies.
    struct PostUndo {
        let post: SocialPost
        let deleting: Bool
        let token = UUID()
        let until = Date().addingTimeInterval(SocialModel.undoSeconds)
    }
    private(set) var postUndo: PostUndo?
    private var postUndoTimer: Task<Void, Never>?

    func offerUndo(_ post: SocialPost, deleting: Bool) {
        guard post.author == me || isWaitingPost(post.id) else { return }
        guard !deleting || !lookingOnly(post.id), sendingWaiting != post.id else { return }
        let prior = postUndo
        postUndoTimer?.cancel()
        let pending = PostUndo(post: post, deleting: deleting)
        postUndo = pending
        if let prior, prior.deleting, prior.post.id != post.id {
            Task { [weak self] in
                guard let self, self.me == prior.post.author else { return }
                await self.delete(prior.post)
            }
        }
        postUndoTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.undoSeconds)) } catch { return }
            await self?.finishPostUndo(pending.token, undo: false)
        }
    }

    func finishPostUndo(_ token: UUID, undo: Bool) async {
        guard let pending = postUndo, pending.token == token else { return }
        postUndo = nil
        postUndoTimer = nil
        guard pending.deleting != undo else {
            if isWaitingPost(pending.post.id) { await drainWaiting() }
            return
        }
        let post = pending.post
        guard post.author == me || isWaitingPost(post.id) else { return }
        if sendingWaiting == post.id { notice = "This post is already sending."; return }
        let queued = isWaitingPost(post.id)
        await delete(post)
        if queued && !waiting.isEmpty { await drainWaiting() }
    }

    public func delete(_ post: SocialPost) async {
        if isWaitingPost(post.id) { return await cancelWaiting(post.id) }
        if lookingOnly(post.id) { return }
        guard deletingPostIDs.insert(post.id).inserted else { return }
        defer { deletingPostIDs.remove(post.id) }
        do {
            if post.audience == .everyone {
                try await server.delete(post.id)
            } else {
                guard let privatePosts else { return }
                try await privatePosts.delete(post)
            }
            deletedPostIDs.insert(post.id)
            // Its files go too, once the post is gone. Only your own folder can be emptied.
            if post.author == me { await removeMedia(post.media) }
            forYou.removeAll { $0.id == post.id }
            following.removeAll { $0.id == post.id }
            saved.removeAll { $0.id == post.id }
            opened[post.id] = nil
            invalidateSharedAudience()
        } catch {
            notice = Self.message(error)
        }
    }

    // MARK: Likes and comments

    /// Only ever adds a like: what a double tap does. A post that's already liked stays liked.
    public func like(_ post: SocialPost) async {
        guard !post.liked, self.post(post.id)?.liked != true else { return }
        await toggleLike(post)
    }

    public func toggleLike(_ post: SocialPost) async {
        if isWaitingPost(post.id) { return }
        if let ref = post.bluesky {
            if lookingOnly(post.id) { return }
            return await toggleBlueskyLike(self.post(post.id) ?? post, ref: ref)
        }
        let post = self.post(post.id) ?? post
        if mustWait(post.id) { return await queueLike(post, attempted: false) }
        if lookingOnly(post.id) { return }
        let liked = !post.liked
        update(post.id) { $0.liked = liked; $0.likes += liked ? 1 : -1 }
        do {
            if post.audience == .everyone { try await server.setLiked(liked, post: post.id) } else { try await privatePosts?.setLiked(liked, post) }
            if liked && post.audience == .everyone { nudge(post.author) }
        } catch {
            update(post.id) { $0.liked = !liked; $0.likes += liked ? -1 : 1 }
            if snapshotStore != nil, Self.isConnectionLoss(error) { return await queueLike(post, attempted: true) }
            notice = Self.message(error)
        }
    }

    // MARK: Reposts

    /// Reposts a public post to your followers, or takes the repost back. It adds the post to your own
    /// Following as "You reposted" at once. Friends and Close-friends posts never get here: they can't be
    /// reposted, and neither can your own.
    public func toggleRepost(_ post: SocialPost) async {
        if lookingOnly(post.id) { return }
        let post = self.post(post.id) ?? post
        if let ref = post.bluesky { return await toggleBlueskyRepost(post, ref: ref) }
        guard post.canRepost(by: me) else {
            notice = post.audience == .everyone ? nil : "Only public posts can be reposted."
            return
        }
        let on = !post.reposted
        update(post.id) { $0.reposted = on; $0.reposts = max(0, $0.reposts + (on ? 1 : -1)) }
        do {
            try await server.setReposted(on, post: post.id)
            if on { nudge(post.author) }
            guard let me else { return }
            if on {
                if !following.contains(where: { $0.id == post.id }) {
                    var entry = post
                    entry.reposted = true
                    entry.reposts = post.reposts + 1
                    entry.repostedBy = Reposter(handle: me, name: nil, date: Date())
                    following.insert(entry, at: 0)
                }
            } else {
                following.removeAll { $0.id == post.id && $0.repostedBy?.handle == me }
            }
        } catch {
            update(post.id) { $0.reposted = !on; $0.reposts = max(0, $0.reposts + (on ? -1 : 1)) }
            notice = Self.message(error)
        }
    }

    public func comments(on post: SocialPost) async throws -> [SocialComment] {
        if post.bluesky != nil {
            return try await blueskyComments(on: post)
        }
        if post.audience == .everyone { return try await server.comments(on: post.id) }
        return privatePosts?.comments(on: post) ?? []
    }

    public func comment(_ text: String, on post: SocialPost, replyingTo parent: UUID?, mayWait: Bool = false) async -> Bool {
        if isWaitingPost(post.id) { return false }
        let queues = mayWait && post.bluesky == nil && mustWait(post.id)
        if !queues, lookingOnly(post.id) { return false }
        if post.bluesky != nil {
            // A selected parent must include the original Bluesky URI and CID.
            guard parent == nil else { return false }
            return await replyOnBluesky(text, to: post, parent: nil)
        }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.count <= PostLimits.comment else {
            notice = body.isEmpty ? "Write a comment first." : "That comment is too long."
            return false
        }
        if queues { return await queueComment(body, on: post, replyingTo: parent, id: UUID(), attempted: false) }
        let before = self.post(post.id)?.comments ?? post.comments
        let id = UUID()
        do {
            if post.audience == .everyone {
                try await server.comment(body, on: post.id, replyingTo: parent)
                nudge(post.author)
            } else {
                try await privatePosts?.comment(body, on: post, replyingTo: parent, id: id)
                try? await loadFollowing()
            }
            // Reading the room back may have counted it already.
            update(post.id) { $0.comments = max($0.comments, before + 1) }
            return true
        } catch {
            if mayWait, snapshotStore != nil, Self.isConnectionLoss(error) {
                return await queueComment(body, on: post, replyingTo: parent, id: id, attempted: true)
            }
            notice = Self.message(error)
            return false
        }
    }

    /// Only the comment's author or the post's owner may delete it, for everyone.
    public func canDelete(_ comment: SocialComment, on post: SocialPost) -> Bool {
        guard let me, post.bluesky == nil else { return false }
        return comment.author.lowercased() == me.lowercased() || post.author.lowercased() == me.lowercased()
    }

    /// Returns the comments that are left, or nil when nothing was removed.
    public func deleteComment(_ comment: SocialComment, on post: SocialPost, from list: [SocialComment]) async -> [SocialComment]? {
        guard canDelete(comment, on: post), !lookingOnly(post.id) else { return nil }
        do {
            if post.audience == .everyone {
                try await server.deleteComment(comment.id)
            } else {
                guard let privatePosts else { throw SocialError.offline }
                try await privatePosts.deleteComment(comment.id, on: post)
                try? await loadFollowing()
            }
        } catch {
            notice = Self.message(error)
            return nil
        }
        // Its replies go with it.
        let left = list.filter { $0.id != comment.id && $0.parent != comment.id }
        setCachedComments(left, for: post.id)
        update(post.id) { $0.comments = left.count }
        return left
    }

    func update(_ id: UUID, _ change: (inout SocialPost) -> Void) {
        if let i = forYou.firstIndex(where: { $0.id == id }) { change(&forYou[i]) }
        if let i = blueskyPosts.firstIndex(where: { $0.id == id }) { change(&blueskyPosts[i]) }
        if let i = blueskyFollowing.firstIndex(where: { $0.id == id }) { change(&blueskyFollowing[i]) }
        if let i = following.firstIndex(where: { $0.id == id }) { change(&following[i]) }
        if let i = saved.firstIndex(where: { $0.id == id }) { change(&saved[i]) }
        if var p = opened[id] { change(&p); opened[id] = p }
        if var post = openedSharedPost, post.id == id {
            change(&post)
            openedSharedPost = post
        }
    }

    public func post(_ id: UUID) -> SocialPost? {
        if let mine = waitingPost(id) { return mine }
        let found = forYou.first { $0.id == id } ?? following.first { $0.id == id } ?? saved.first { $0.id == id }
            ?? blueskyPosts.first { $0.id == id } ?? blueskyFollowing.first { $0.id == id } ?? opened[id]
        return found?.bluesky == nil || blueskyOn ? found : nil
    }

    /// Keeps a post opened from somewhere outside the feeds (a Bluesky profile), so its page can find it.
    func remember(opened post: SocialPost) {
        if self.post(post.id) == nil { opened[post.id] = post }
    }

    private func canShowPrivatePost(_ post: SocialPost, to viewer: String) -> Bool {
        guard let room = post.room, let privatePosts, privatePosts.unavailableReason == nil,
              Self.same(post.author, viewer) || followingSet.contains(post.author.lowercased()) else { return false }
        return privatePosts.rooms.localMembership(in: room, for: viewer) == true
    }

    private func roomPost(_ id: UUID) -> SocialPost? {
        _ = alertRevision // Rooms aren't observed themselves. This redraws the page when one changes.
        return privatePosts?.timelines.values.lazy.compactMap { $0.posts.first { $0.id == id } }.first
    }

    func postForDetail(_ id: UUID) -> SocialPost? {
        if let mine = waitingPost(id) { return mine }
        // An alert can open a post the feeds filter out. It's read from its room each time, never copied, so a
        // change or removal there shows here.
        guard !deletedPostIDs.contains(id), let post = post(id) ?? roomPost(id), !blockedAuthors.contains(post.author.lowercased()) else { return nil }
        if post.audience == .everyone { return post }
        // A saved Friends post can be opened while this person is still let into its room.
        if savedOnly.contains(id), let viewer = me ?? savedCopy?.username, mayStillRead(post, as: viewer) { return post }
        guard let me, canShowPrivatePost(post, to: me) else { return nil }
        return post
    }

    /// Ask can use the selected post only while the current viewer can still see it locally.
    public func postForAsk(_ id: UUID) -> SocialPost? {
        guard let me, !deletedPostIDs.contains(id) else { return nil }
        if let post = postForDetail(id) { return post }
        if let own = cachedPosts(by: me)?.first(where: { $0.id == id && Self.same($0.author, me) }),
           own.audience == .everyone || canShowPrivatePost(own, to: me) { return own }
        guard let post = openedSharedPost, post.id == id, !blockedAuthors.contains(post.author.lowercased()),
              post.audience == .everyone || canShowPrivatePost(post, to: me) else { return nil }
        return post
    }

    /// Keep the same audience checks as opening a post, including for cached private feeds.
    public func headlinesForAsk(limit: Int, question: String = "") -> [SocialPost] {
        guard let me else { return [] }
        var seen = Set<UUID>()
        let query = question.lowercased()
        let candidates: [SocialPost]
        if query.contains("my posts") || query.contains("own posts") {
            candidates = (mixedForYou + mixedFollowing + saved + (cachedPosts(by: me) ?? []))
                .filter { Self.same($0.author, me) }.sorted { $0.date > $1.date }
        } else if query.contains("following") {
            candidates = mixedFollowing
        } else if query.contains("for you") {
            candidates = mixedForYou
        } else {
            candidates = (mixedForYou + mixedFollowing).sorted { $0.date > $1.date }
        }
        // Not a lazy filter: those run more than once, and `seen` would answer differently the second time.
        var posts: [SocialPost] = []
        for candidate in candidates where posts.count < limit && seen.insert(candidate.id).inserted {
            if let post = postForAsk(candidate.id) { posts.append(post) }
        }
        return posts
    }

    public func feedsForAsk(_ post: SocialPost) -> String {
        var labels: [String] = []
        if mixedForYou.contains(where: { $0.id == post.id }) { labels.append("For You") }
        if mixedFollowing.contains(where: { $0.id == post.id }) { labels.append("Following") }
        if let me, Self.same(post.author, me) { labels.append("My posts") }
        return labels.joined(separator: ", ")
    }

    public func repliesForAsk(_ post: SocialPost) async throws -> [SocialComment] {
        guard postForAsk(post.id) == post else { return [] }
        let replies = try await comments(on: post)
        guard postForAsk(post.id) == post else { return [] }
        return replies.filter { !blockedAuthors.contains($0.author.lowercased()) }
    }

    /// A local check for a task's chip. Opening a post still requires current access.
    public func taskSourceAvailability(_ id: UUID) -> TaskSourceAvailability {
        if deletedPostIDs.contains(id) { return .missing }
        return me != nil && postForDetail(id) != nil ? .available : .unavailable
    }

    private func searchablePosts() -> [SocialPost] {
        guard let me else { return [] }
        let loaded = Set(privatePosts?.timelines.values.flatMap { $0.posts.map(\.id) } ?? [])
        var seen = Set<UUID>()
        return (forYou + following + saved).filter { post in
            let author = post.author.lowercased()
            guard !blockedAuthors.contains(author) else { return false }
            let mayRead = post.audience == .everyone
                || ((Self.same(post.author, me) || loaded.contains(post.id)) && canShowPrivatePost(post, to: me))
            return mayRead && seen.insert(post.id).inserted
        }
    }

    public func searchablePost(_ id: UUID) -> SocialPost? {
        guard let me, let post = forYou.first(where: { $0.id == id })
            ?? following.first(where: { $0.id == id }) ?? saved.first(where: { $0.id == id }),
            !blockedAuthors.contains(post.author.lowercased()) else { return nil }
        if post.audience == .everyone { return post }
        let loaded = post.room.flatMap { privatePosts?.timelines[$0]?.posts.contains(where: { $0.id == id }) }
        guard (Self.same(post.author, me) || loaded == true), canShowPrivatePost(post, to: me) else { return nil }
        return post
    }

    public func searchLoadedPosts(_ query: String) throws -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return [] }
        return try searchablePosts().compactMap { post in
            try Task.checkCancellation()
            let text = "\(post.headline) \(post.body) \(post.author)"
            guard terms.allSatisfy({ SearchText.find($0, in: text) != nil }) else { return nil }
            return SearchHit(module: .social, itemID: post.id.uuidString, title: post.headline,
                             detail: Handle.display(post.author) + (post.bluesky == nil ? "" : " · Bluesky"), date: post.feedDate)
        }
    }

    /// Posts opened from a profile, which aren't in either feed.
    var opened: [UUID: SocialPost] = [:] {
        didSet { if opened.keys != oldValue.keys { alertRevision += 1 } }
    }

    func resetBlueskyViewer() {
        blueskyFollowing = []
        blueskyRecords = [:]
        let posts = blueskyPosts + saved + Array(opened.values)
        for post in posts where post.bluesky != nil {
            update(post.id) { $0.liked = false; $0.reposted = false }
        }
    }

    func discardBlueskyPosts() {
        opened = opened.filter { $0.value.bluesky == nil }
        saved.removeAll { $0.bluesky != nil }
        for path in mediaOrder where URL(string: path).map(BlueskyRules.isImageURL) == true { mediaCache[path] = nil }
        mediaOrder.removeAll { mediaCache[$0] == nil }
    }

    /// A public post that isn't in any list here, such as one a task links to.
    public func fetchPost(_ id: UUID) async {
        guard post(id) == nil, let found = try? await server.post(id) else { return }
        opened[id] = found
    }

    public func remember(_ posts: [SocialPost]) {
        for post in posts { opened[post.id] = post }
    }

    // MARK: People

    public func profile(_ username: String) async throws -> SocialProfile {
        #if DEBUG
        if usesHomeSample {
            if case .failed(let message) = phase { throw SocialError.failed(message) }
            if let profile = sampleProfiles[username] { return profile }
            if let person = samplePeople.first(where: { $0.username == username }) { return person.profile }
            return SocialProfile(username: username, displayName: nil, bio: nil)
        }
        #endif
        guard let profile = try await server.profile(username) else { throw SocialError.noSuchPerson(username) }
        if photos[username] == nil, let found = try? await profiles?.profile(of: username), let photo = found.photo {
            photos[username] = photo
        }
        return profile
    }

    /// A profile's posts, newest first, one page at a time: the public ones from Totality's server and the
    /// Friends and Close-friends ones from rooms this person is already in. On your own profile that's all
    /// of yours. On anyone else's it's only what their rooms let you read, so a post you aren't let in on
    /// never shows, not even as a gap. The first page reads the rooms again, so it isn't left to whatever
    /// the feed last managed to read.
    public func posts(by username: String, before: Date? = nil) async throws -> [SocialPost] {
        #if DEBUG
        if usesHomeSample { return before == nil ? samplePosts[username] ?? [] : [] }
        #endif
        if before == nil {
            do { try await loadPrivate() } catch {
                if !error.isStop { notice = "Friends posts didn't load: \((error as? SharedRoomError)?.message ?? "try again")." }
            }
        }
        let publicPosts = try await server.posts(by: username, before: before)
        var privateOnes = decrypted(by: username).filter { post in before.map { post.feedDate < $0 } ?? true }
        // A full public page stops at its oldest post; private ones older than that wait for the next page,
        // so the two stay in date order across pages and none shows twice.
        if publicPosts.count >= SocialPage.size, let oldest = publicPosts.map(\.feedDate).min() {
            privateOnes = privateOnes.filter { $0.feedDate >= oldest }
        }
        let page = (publicPosts + privateOnes).sorted { $0.feedDate > $1.feedDate }
        if before == nil { keepProfile(page, of: username) }
        return page
    }

    /// Whether a page of a profile's posts could be followed by another.
    public func hasMore(after page: [SocialPost]) -> Bool {
        page.filter { $0.audience == .everyone }.count >= SocialPage.size
    }

    /// The count on a profile. Yours counts everything you've posted, whoever it's for. Anyone else's is
    /// Totality's public count and nothing more, so it never hints at Friends or Close-friends posts.
    public func postCount(_ profile: SocialProfile) -> Int {
        guard let me, Self.same(profile.username, me) else { return profile.posts }
        return profile.posts + decrypted(by: me).count
    }

    /// Decrypted posts written by this person. The author is the room's owner, checked as the room was read.
    private func decrypted(by username: String) -> [SocialPost] {
        privateFeed.filter { Self.same($0.author, username) }
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }

    func nudge(_ username: String) {
        guard let me, !Self.same(username, me) else { return }
        onActivity?([username.lowercased()])
    }

    public func setFollowing(_ follow: Bool, _ username: String) async -> Bool {
        if me == nil, savedShowing { notice = savedRefusal; return false }
        do {
            #if DEBUG
            if usesHomeSample {
                var person = try await profile(username)
                person.requested = follow && person.privateAccount
                person.iFollow = follow && !person.privateAccount
                sampleProfiles[username] = person
                if let i = samplePeople.firstIndex(where: { $0.username == username }) {
                    samplePeople[i].iFollow = person.iFollow
                    samplePeople[i].requested = person.requested
                }
                return true
            }
            #endif
            let viewer = me
            try await server.setFollowing(follow, username)
            let current = follow ? (try? await server.profile(username)) : nil
            guard viewer == me else { return false }
            outgoingRequests.remove(username)
            if follow {
                if current?.iFollow == true { followingSet.insert(username) }
                else {
                    followingSet.remove(username)
                    if current?.requested == true { outgoingRequests.insert(username) }
                }
            } else {
                followingSet.remove(username)
                following.removeAll { Self.same($0.repostedBy?.handle ?? $0.author, username) }
                privateFeed.removeAll { Self.same($0.author, username) }
                privateStories.removeAll { Self.same($0.author, username) }
                stories.removeAll { Self.same($0.author, username) }
            }
            invalidateSharedAudience()
            if follow { nudge(username) }
            friends = Set((try? await server.friends()) ?? Array(friends))
            return true
        } catch {
            notice = Self.message(error)
            return false
        }
    }

    public func followers(of username: String) async -> [String] { (try? await server.followers(of: username)) ?? [] }
    public func followed(by username: String) async -> [String] { (try? await server.followed(by: username)) ?? [] }

    public func search(_ query: String) async -> [SocialProfile] {
        guard query.trimmingCharacters(in: .whitespaces).count >= 1 else { return [] }
        return (try? await server.searchPeople(query)) ?? []
    }

    // MARK: Leftover files

    /// Removes files that belong to no post any more. Any that can't go now are remembered on this device,
    /// without their keys, and tried again on the next load, so a failed removal never leaves a file
    /// behind silently.
    func removeMedia(_ items: [PostMedia]) async {
        let items = items.map(\.forServer)
        guard !items.isEmpty else { return }
        do {
            try await server.removeMedia(items)
        } catch {
            rememberLeftovers(Array(Set(leftoverMedia() + items)))
        }
    }

    /// Tries again to remove what an earlier removal couldn't.
    func removeLeftoverMedia() async {
        let waiting = leftoverMedia()
        guard !waiting.isEmpty else { return }
        do {
            try await server.removeMedia(waiting)
            rememberLeftovers([])
        } catch {}
    }

    /// Paths and sizes only: a sealed file's key is never written here.
    func leftoverMedia() -> [PostMedia] {
        guard let me, let data = remembered.data(forKey: "social.leftoverMedia." + me) else { return [] }
        return (try? JSONDecoder().decode([PostMedia].self, from: data)) ?? []
    }

    private func rememberLeftovers(_ items: [PostMedia]) {
        guard let me else { return }
        let key = "social.leftoverMedia." + me
        if items.isEmpty { remembered.removeObject(forKey: key); return }
        remembered.set(try? JSONEncoder().encode(items.map(\.forServer).sorted { $0.path < $1.path }), forKey: key)
    }

    private func rememberedCloseFriends(of account: String) -> Set<String> {
        Set(remembered.stringArray(forKey: "social.closeFriends." + account) ?? [])
    }

    private func loadReaderReceipts(for account: String) {
        guard readerReceiptOwner != account else { return }
        readerReceiptOwner = account
        // Earlier versions kept only post IDs. A Reader ID is needed to check whether the copy exists.
        readerReceipts = remembered.dictionary(forKey: "social.readerReceipts." + account) as? [String: String] ?? [:]
    }

    private func rememberedPrivateSaves(of account: String) -> Set<UUID> {
        Set((remembered.stringArray(forKey: "social.privateSaves." + account) ?? []).compactMap(UUID.init(uuidString:)))
    }

    private func remember(privateSaves ids: Set<UUID>) {
        guard let me else { return }
        remembered.set(ids.map(\.uuidString).sorted(), forKey: "social.privateSaves." + me)
    }

    private func remember(closeFriends people: Set<String>) {
        guard let me else { return }
        remembered.set(people.sorted(), forKey: "social.closeFriends." + me)
    }

    /// Close friends are chosen from the people you follow. They're the members of your Close-friends room.
    public func setCloseFriends(_ people: Set<String>) async -> Bool {
        #if DEBUG
        if usesHomeSample { closeFriends = people; return true }
        #endif
        guard let privatePosts, privateReason == nil else {
            notice = privateReason
            return false
        }
        do {
            // A list this device remembers means the room exists; if it hasn't loaded yet, wait rather than
            // make a second, empty one beside it.
            if try await privatePosts.members(.closeFriends) == nil, let me, !rememberedCloseFriends(of: me).isEmpty {
                notice = "Close friends are still loading. Try again in a moment."
                return false
            }
            try await privatePosts.setMembers(people, of: .closeFriends)
            closeFriends = people
            remember(closeFriends: people)
            return true
        } catch {
            notice = Self.message(error)
            return false
        }
    }

    // MARK: Safety

    public func save(_ new: SocialSettings) async -> Bool {
        do {
            try await server.save(new)
            if new.privateAccount != settings.privateAccount { invalidateSharedAudience() }
            settings = new
            followRequests = new.privateAccount ? ((try? await server.followRequests()) ?? []) : []
            return true
        } catch {
            notice = Self.message(error)
            return false
        }
    }

    func loadFollowRequests() async {
        guard settings.privateAccount, let found = try? await server.followRequests() else { return }
        followRequests = found
    }

    var requestLog: ActivityLog?
    private var answering: Set<String> = []

    @discardableResult
    public func answerRequest(_ username: String, approve: Bool, event: UUID? = nil) async -> Bool {
        guard answering.insert(username).inserted else { return false }
        defer { answering.remove(username) }
        let account = accountID
        do {
            #if DEBUG
            if usesHomeSample {
                guard sampleRequests[username] == event, sampleRequests[username] != nil else { return false }
                sampleRequests[username] = nil
                sampleProfiles[username]?.followsMe = approve
            } else {
                try await answerPending(username, approve: approve, event: event, account: account)
            }
            #else
            try await answerPending(username, approve: approve, event: event, account: account)
            #endif
            guard accountID == account else { return false }
            followRequests.removeAll { $0 == username }
            invalidateSharedAudience()
            if let log = requestLog, log.owner == account {
                for entry in log.entries where entry.module == .social && entry.target.kind == "request"
                    && entry.target.item == username && (event == nil || entry.target.event == event?.uuidString) {
                    log.resolveRequest(entry.id, profile: NotificationTarget(module: .social, kind: "profile", item: username, owner: account))
                }
            }
            return true
        } catch {
            if account == accountID { notice = Self.message(error) }
            return false
        }
    }

    private func answerPending(_ username: String, approve: Bool, event: UUID?, account: String?) async throws {
        guard try await server.followRequests().contains(username) else {
            followRequests.removeAll { $0 == username }
            throw SocialError.refused("This request is no longer here.")
        }
        if let event, try await server.pendingRequest(username, id: event) == false {
            throw SocialError.refused("This request is no longer here.")
        }
        guard accountID == account, !Task.isCancelled else { throw CancellationError() }
        if approve { try await server.approveFollower(username) }
        else if let event { try await server.declineRequest(username, id: event) }
        else { try await server.removeFollower(username) }
    }

    /// Stops someone following you. They aren't told; they just stop seeing a private account's posts.
    /// They also leave your encrypted Friends room and your Close friends straight away, so your next
    /// Friends or Close-friends post doesn't reach them.
    public func removeFollower(_ username: String) async -> Bool {
        #if DEBUG
        if usesHomeSample {
            sampleProfiles[username]?.followsMe = false
            if let i = samplePeople.firstIndex(where: { $0.username == username }) { samplePeople[i].followsMe = false }
            return true
        }
        #endif
        do { try await server.removeFollower(username) } catch { notice = Self.message(error); return false }
        invalidateSharedAudience()
        friends.remove(username)
        if let privatePosts, privateReason == nil {
            friends = Set((try? await server.friends()) ?? Array(friends))
            if closeFriends.contains(username) { _ = await setCloseFriends(closeFriends.subtracting([username])) }
            if (try? await privatePosts.members(.friends))?.contains(username) == true {
                try? await privatePosts.setMembers(friends, of: .friends)
            }
        }
        return true
    }

    /// Muting hides their posts from your feeds. They aren't told.
    public func setMuted(_ muted: Bool, _ profile: SocialProfile) async -> Bool {
        #if DEBUG
        if usesHomeSample { sampleProfiles[profile.username] = profile; sampleProfiles[profile.username]?.muted = muted; return true }
        #endif
        guard let id = profile.id else { return false }
        do {
            try await server.setMuted(muted, id)
            let author = profile.username.lowercased()
            if muted {
                mutedAuthors.insert(author)
                forYou.removeAll { Self.same($0.author, author) }
                following.removeAll { Self.same($0.author, author) }
                stories.removeAll { Self.same($0.author, author) }
            } else {
                mutedAuthors.remove(author)
                try? await loadFollowing()
            }
            return true
        } catch {
            notice = Self.message(error)
            return false
        }
    }

    /// Blocking is Totality-wide: neither of you sees the other's posts, likes, comments or follows, and it
    /// covers Messages too. They aren't told. Blocking also takes them out of your encrypted rooms.
    public func setBlocked(_ blocked: Bool, _ profile: SocialProfile) async -> Bool {
        #if DEBUG
        if usesHomeSample {
            if blocked { blockedAuthors.insert(profile.username) } else { blockedAuthors.remove(profile.username) }
            return true
        }
        #endif
        guard let id = profile.id else { return false }
        let account = me ?? ""
        do {
            // The server ends the friendship too, both ways, so unblocking doesn't bring it back.
            try await server.setBlocked(blocked, id)
            if blocked { blockedAuthors.insert(profile.username.lowercased()) } else { blockedAuthors.remove(profile.username.lowercased()) }
            invalidateSharedAudience()
            if blocked {
                do { try await blockList?.block(profile.username.lowercased(), by: account) } catch {
                    notice = "Blocked. Messages isn't connected, so it follows when it is."
                }
                hide(profile.username)
                if let privatePosts, privateReason == nil {
                    if closeFriends.contains(profile.username) { _ = await setCloseFriends(closeFriends.subtracting([profile.username])) }
                    try? await privatePosts.setMembers(Set(try await server.friends()), of: .friends)
                }
            }
            return true
        } catch {
            notice = Self.message(error)
            return false
        }
    }

    /// A block lifted from the Blocked people list. Following each other again is up to both of you.
    /// A block made in Messages, already on the server.
    public func blockMade(_ username: String) async {
        blockedAuthors.insert(username.lowercased())
        invalidateSharedAudience()
        hide(username)
        if let privatePosts, privateReason == nil {
            if let close = closeFriends.first(where: { Self.same($0, username) }) { _ = await setCloseFriends(closeFriends.subtracting([close])) }
            if let left = try? await server.friends() { try? await privatePosts.setMembers(Set(left), of: .friends) }
        }
    }

    private func hide(_ username: String) {
        if let followed = followingSet.first(where: { Self.same($0, username) }) { followingSet.remove(followed) }
        if let friend = friends.first(where: { Self.same($0, username) }) { friends.remove(friend) }
        forYou.removeAll { Self.same($0.author, username) }
        following.removeAll { Self.same($0.author, username) }
        stories.removeAll { Self.same($0.author, username) }
        privateFeed.removeAll { Self.same($0.author, username) }
        privateStories.removeAll { Self.same($0.author, username) }
    }

    public func blockLifted(_ username: String) async {
        blockedAuthors.remove(username.lowercased())
        invalidateSharedAudience()
        await loadForYou()
    }

    /// "Block them too" is offered for anyone but yourself. A Bluesky account isn't a Totality one.
    func canBlock(_ username: String) -> Bool {
        me != nil && !Self.same(username, me ?? "") && !username.contains(".")
    }

    func blockAfterReport(_ username: String) async -> Bool {
        guard let profile = try? await profile(username) else { return false }
        return await setBlocked(true, profile)
    }

    /// Sends a report to Totality's moderator. It names the person, and the post or comment when there is one.
    /// Friends and Close-friends posts are end-to-end encrypted, so the moderator gets only the person's
    /// name and the reason, never the post.
    public func report(_ username: String, post: SocialPost?, comment: SocialComment?, reason: ReportReason) async -> Bool {
        #if DEBUG
        if usesHomeSample { return true }
        #endif
        let publicPost = post?.audience == .everyone ? post?.id : nil
        do {
            try await server.report(username, post: publicPost, comment: publicPost == nil ? nil : comment?.id, reason: reason.rawValue)
            notice = "Thanks. Your report went to Totality's moderator."
            return true
        } catch {
            notice = Self.message(error)
            return false
        }
    }

    func reportBackground(_ username: String, key: String) async -> Bool {
        do {
            try await server.report(username, post: nil, comment: nil, reason: "Background image: \(key)")
            notice = "Thanks. Your report went to Totality's moderator."
            return true
        } catch {
            notice = Self.message(error)
            return false
        }
    }

    // MARK: Other modules

    /// What Add to Tasks starts from: the post's headline, and a link back to it.
    public func taskDraft(_ post: SocialPost) -> TaskDraft {
        let title = String(post.headline.prefix(120))
        return TaskDraft(title: title, source: TaskSource(
            module: .social, itemID: post.id.uuidString, title: title, detail: Handle.display(post.author),
            quote: String(post.body.prefix(280))
        ))
    }

    /// A copy of the post as a Reader note. It's yours from then on: sealed in the Reader, and it stays
    /// even if the author deletes the post.
    public func isSavedToReader(_ post: SocialPost) -> Bool { readerReceipts[post.id.uuidString] != nil }
    public func isSavingToReader(_ post: SocialPost) -> Bool { savingToReader.contains(post.id) }

    @discardableResult
    public func saveToReader(_ post: SocialPost) async -> ContentRef? {
        guard let receiver else {
            notice = "The Reader isn't open on this phone yet."
            return nil
        }
        guard !savingToReader.contains(post.id) else { return nil }
        guard let owner = me else {
            notice = phase == .loading ? "Social is still opening. Try again in a moment." : "Sign in to save this post to the Reader."
            return nil
        }
        loadReaderReceipts(for: owner)
        let session = readerSaveSession
        let key = post.id.uuidString
        savingToReader.insert(post.id)
        defer {
            if readerSaveSession == session { savingToReader.remove(post.id) }
        }
        notice = nil
        do {
            if let saved = readerReceipts[key], let id = UUID(uuidString: saved) {
                let ref = ContentRef(module: .reader, kind: .note, id: id, keyRef: .crk(objectID: id), preview: .init(title: ""))
                let current = try await receiver.current(ref)
                guard readerSaveSession == session else { return nil }
                if let current {
                    notice = "Already saved to the Reader."
                    return current
                }
            }
        } catch {
            if readerSaveSession == session { notice = "The Reader couldn’t check this copy. Try again." }
            return nil
        }
        let title = String(post.headline.prefix(120))
        let tags = post.tags.isEmpty ? "" : "\n\n" + post.tags.map { "#" + $0 }.joined(separator: " ")
        var body = post.body + tags + "\n\n— \(post.groupName ?? post.displayName) (\(post.groupName == nil ? "" : "by ")\(Handle.display(post.author))), \(post.date.formatted(date: .abbreviated, time: .shortened)), \(post.audience.name) on Social"
        if !post.media.isEmpty {
            body += "\n\nThis note contains the post text. Media stays in Social."
        }
        if let source = SharePolicy.link(for: post) {
            body += "\n\n[Open original post](\(source.absoluteString))"
        }
        do {
            let ref = try await receiver.receive(noteTitled: title, body: body)
            guard readerSaveSession == session else { return nil }
            readerReceipts[key] = ref.id.uuidString
            remembered.set(readerReceipts, forKey: "social.readerReceipts." + owner)
            notice = "Saved to the Reader."
            return ref
        } catch {
            if readerSaveSession == session { notice = "That didn't reach the Reader. Try again." }
            return nil
        }
    }

    func openInReader(_ receipt: ContentRef) async {
        guard let receiver else { return }
        let session = readerSaveSession
        do {
            let current = try await receiver.current(receipt)
            guard readerSaveSession == session else { return }
            if let current { onOpenInReader?(current) }
            else { notice = "This Reader copy is no longer available." }
        } catch {
            if readerSaveSession == session { notice = "The Reader couldn’t open this copy. Try again." }
        }
    }

    // MARK: Saves

    public func toggleSaved(_ post: SocialPost) async {
        if lookingOnly(post.id) { return }
        if let ref = post.bluesky { return await toggleBlueskySaved(self.post(post.id) ?? post, ref: ref) }
        guard post.audience == .everyone else {
            toggleSavedPrivate(post)
            return
        }
        let on = !post.saved
        update(post.id) { $0.saved = on }
        do {
            try await server.setSaved(on, post: post.id)
            if on { if !saved.contains(where: { $0.id == post.id }) { var p = post; p.saved = true; saved.insert(p, at: 0) } } else { saved.removeAll { $0.id == post.id } }
        } catch {
            update(post.id) { $0.saved = !on }
            notice = Self.message(error)
        }
    }

    /// A Friends or Close-friends post is saved on this phone only: its ID, never its words.
    private func toggleSavedPrivate(_ post: SocialPost) {
        let on = !(self.post(post.id)?.saved ?? post.saved)
        if on { savedPrivate.insert(post.id) } else { savedPrivate.remove(post.id) }
        remember(privateSaves: savedPrivate)
        update(post.id) { $0.saved = on }
        if on {
            if !saved.contains(where: { $0.id == post.id }) { var p = post; p.saved = true; saved.insert(p, at: 0) }
            notice = "Saved on this phone only. It isn't sent to Totality's server."
        } else {
            saved.removeAll { $0.id == post.id }
        }
    }

    public func loadSaved() async {
        #if DEBUG
        if usesHomeSample { savedLoaded = true; return }
        #endif
        _ = await reloadSaved(reportNotice: true)
    }

    private func reloadSaved(reportNotice: Bool) async -> RefreshOutcome {
        defer { savedLoaded = true }
        do {
            let native = try await server.saved()
            var onServer = native
            if let turn = await blueskyAccess() {
                let bluesky = await savedBluesky(turn: turn)
                if isCurrentBluesky(turn) { onServer += bluesky }
            }
            await loadSavedBlueskyLinks()
            let mine = (following + privateFeed).filter { $0.audience != .everyone && savedPrivate.contains($0.id) }
            var seen = Set<UUID>()
            savedOnly.subtract(onServer.map(\.id))
            saved = (onServer + mine.map { var p = $0; p.saved = true; return p }).filter { seen.insert($0.id).inserted }
            return .done
        } catch {
            if reportNotice { notice = Self.message(error) }
            return Self.refreshFailure(error)
        }
    }

    static func refreshFailure(_ error: any Error) -> RefreshOutcome {
        if (error as? SocialError) == .offline { return .offline }
        return .failed(message(error))
    }

    static func message(_ error: any Error) -> String {
        if let error = error as? SocialError { return error.message }
        if let error = error as? SharedRoomError { return error.message }
        return "That didn't go through. Try again."
    }
}


/// Home search only reads the posts already loaded for this Social session.
public struct SocialSearcher: ModuleSearcher {
    public let module = ModuleID.social
    public let kinds: Set<ContentKind> = []
    private let model: SocialModel

    public init(model: SocialModel) { self.model = model }

    public func search(_ query: String) async throws -> [SearchHit] {
        try await model.searchLoadedPosts(query)
    }
}
