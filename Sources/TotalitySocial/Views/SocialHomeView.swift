import SwiftUI
import TotalityCore
import TotalityUI

/// Where Social opens: For You shows public posts, and Following shows posts from people you follow,
/// newest first, with Friends and Close-friends posts mixed in (the approved canvas, issue 149).
public struct SocialHomeView: View {
    @Environment(\.openURL) private var openURL
    @Bindable var model: SocialModel
    let onClose: () -> Void
    let sharedRevision: @MainActor () -> [UUID]?
    @State private var path = NavigationPath()
    @State private var composing = false
    #if DEBUG
    @State private var sampleMenu: SocialPost?
    #endif
    @State private var publishedPost: UUID?
    /// Friends is Following narrowed to the posts only friends can see (Friends and Close friends).
    #if DEBUG
    @State private var sampleBlockedGroups = false
    #endif
    @State private var friendsOnly = false
    @State private var showingPrivacy = false
    @State private var newStory = false
    @State private var showingActivity = false
    @State private var showingRequests = false
    @State private var activityTarget: NotificationTarget?
    /// The stories open in the viewer, taken when it opened, and whose to start with.
    @State private var watching: StoryWatch?

    public init(model: SocialModel, sharedRevision: @escaping @MainActor () -> [UUID]? = { [] }, onClose: @escaping () -> Void) {
        self.model = model
        self.sharedRevision = sharedRevision
        self.onClose = onClose
    }

    enum Route: Hashable {
        case post(UUID)
        case searchPost(UUID)
        case publicPost(UUID)
        case sharedPost(SharedContentLink.Shared)
        case profile(String)
        /// Someone's Followers (or Following) list.
        case people(String, followers: Bool)
        /// Someone on Bluesky, read-only (issue 303).
        case blueskyProfile(String)
        case findPeople
        case saved
        case tag(String)
    }

    public var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                header
                content
            }
            .background(Backdrop().ignoresSafeArea())
            .noticeBanner($model.notice)
            .modifier(SocialUndo(model: model))
            // Swiping in from the left edge goes back to the app's home, as in every other module.
            .edgeSwipeBack(onClose, closesModule: true)
            .clearsBottomBar()
            .navigationDestination(for: Route.self) { route in
                Group {
                    switch route {
                    case .post(let id): PostDetailView(model: model, id: id, onBack: back, open: open)
                            .edgeSwipeBack(back)
                    case .searchPost(let id): PostDetailView(model: model, id: id, onBack: back, open: open, loadedOnly: true)
                            .edgeSwipeBack(back)
                    case .publicPost(let id):
                        let ref = ContentRef(module: .social, kind: .post, id: id, keyRef: .plain, preview: .init(title: ""))
                        PostDetailView(model: model, id: id, onBack: back, open: open, shared: .init(ref: ref, author: nil),
                                       sharedRevision: sharedRevision, publicLinkOnly: true)
                            .edgeSwipeBack(back)
                    case .sharedPost(let shared):
                        PostDetailView(model: model, id: shared.ref.id, onBack: back, open: open, shared: shared, sharedRevision: sharedRevision)
                            .edgeSwipeBack(back)
                    case .findPeople: PeopleSearchView(model: model, onBack: back, open: open)
                            .edgeSwipeBack(back)
                            .noticeBanner($model.notice)
                    case .saved: SavedPostsView(model: model, onBack: back, open: open)
                            .edgeSwipeBack(back)
                            .noticeBanner($model.notice)
                    case .tag(let name): TagPostsView(model: model, name: name, onBack: back, open: open)
                            .edgeSwipeBack(back)
                    case .profile(let name): SocialProfileView(model: model, username: name, open: open, onActivity: { showingActivity = true })
                            .edgeSwipeBack(back)
                            .noticeBanner($model.notice)
                    case .people(let name, let followers): FollowListView(model: model, username: name, followers: followers, open: open)
                            .edgeSwipeBack(back)
                            .noticeBanner($model.notice)
                    case .blueskyProfile(let handle): BlueskyProfileView(model: model, handle: handle, open: open)
                            .edgeSwipeBack(back)
                            .noticeBanner($model.notice)
                    }
                }
                .modifier(SocialUndo(model: model))
                // Every pushed page has its own Back, so the system's never shows beside it.
                .hidesNavigationBar()
                .clearsBottomBar()
            }
            .hidesNavigationBar()
        }
        .sheet(item: $model.blueskyConnectFor) { post in BlueskyConnectSheet(model: model, post: post) }
        .alert(model.blueskyFailure?.title ?? "", isPresented: Binding(
            get: { model.blueskyFailure != nil }, set: { if !$0 { model.blueskyFailure = nil } }
        )) {
            Button("Close", role: .cancel) {}
        } message: {
            Text(model.blueskyFailure?.detail ?? "")
        }
        // Any #tag link, in a post's text or on a card, opens that tag's posts.
        .environment(\.openURL, OpenURLAction { url in
            guard let name = PostTags.tag(from: url) else {
                openURL(url)
                return .handled
            }
            model.showTag(name)
            return .handled
        })
        // A tapped tag leaves the post or profile it was tapped in and shows the feed filtered to it.
        .onChange(of: model.tagRequests) { _, _ in
            path = NavigationPath()
            watching = nil
            if let name = model.tag {
                model.tag = nil
                path.append(Route.tag(name))
            }
        }
        .sheet(isPresented: $showingActivity, onDismiss: {
            guard let target = activityTarget else { return }
            activityTarget = nil
            Task { await NotificationHub.shared.respond(to: target, action: nil, text: nil) }
        }) {
            #if DEBUG
            if model.usesHomeSample {
                SocialDebugAlerts(model: model, page: "activity") { showingActivity = false }
            } else { activityList }
            #else
            activityList
            #endif
        }
        .sheet(isPresented: $composing, onDismiss: openPublishedPost) {
            ComposeView(model: model, onPublished: { post in
                model.offerUndo(post, deleting: false)
                publishedPost = post.id
                composing = false
            }) { composing = false }
        }
        .onChange(of: model.requestsStoryComposer) { _, requested in
            guard requested else { return }
            model.requestsStoryComposer = false
            newStory = true
        }
        .storyComposerCover(isPresented: $newStory) { StoryComposer(model: model) { newStory = false } }
        .storyCover(item: $watching) { watch in
            StoryViewer(model: model, rings: watch.rings, start: watch.author) { watching = nil }
        }
        .onChange(of: model.requestedStories, initial: true) { _, author in
            guard let author else { return }
            model.requestedStories = nil
            openStories(author)
        }
        .onAppear { model.readingFeed() }
        .task { if model.phase == .loading { await model.load() } }
        .onDisappear { Task { await model.flushShown() } }
        .onChange(of: model.homeRequest, initial: true) { _, request in
            guard let request else { return }
            model.homeRequest = nil
            switch request {
            case .compose: composing = true
            case .search: open(.findPeople)
            case .followRequests: showingRequests = true
            case .post(let id): open(.post(id))
            }
        }
        .sheet(isPresented: $showingPrivacy) { SocialSettingsView(model: model, onEditCover: nil) { showingPrivacy = false } }
        #if DEBUG
        .sheet(isPresented: $sampleBlockedGroups) {
            BlockedGroupsSheet(directory: SampleBlockedGroups()) { sampleBlockedGroups = false }
        }
        #endif
        #if DEBUG
        .onAppear { openDebugPage() }
        .overlay(alignment: .top) {
            if let sampleMenu {
                ZStack(alignment: .top) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { self.sampleMenu = nil }
                    PostMoreMenu(model: model, post: sampleMenu, expanded: true, onGone: { self.sampleMenu = nil })
                        .padding(.top, Space.s4)
                }
            }
        }
        #endif
        .sheet(isPresented: $showingRequests) { FollowRequestsView(model: model) { showingRequests = false } }
        .modifier(RequestedNavObservers(
            model: model,
            onOpen: open,
            onSharedRoom: handleSharedRoom
        ))
    }

    private var activityList: some View {
        ActivityView(selected: .social, photos: { model.photos[$0] }, onOpen: { entry in
            activityTarget = entry.target
            showingActivity = false
        }) { showingActivity = false }
    }

    private struct RequestedNavObservers: ViewModifier {
        let model: SocialModel
        let onOpen: (Route) -> Void
        let onSharedRoom: (String) -> Void

        func body(content: Content) -> some View {
            content
                .onChange(of: model.requestedPost, initial: true) { _, id in
                    guard let id, model.requestedSharedRoom == nil else { return }
                    model.requestedPost = nil
                    onOpen(.post(id))
                }
                .onChange(of: model.requestedPublicPost, initial: true) { _, id in
                    guard let id else { return }
                    model.requestedPublicPost = nil
                    onOpen(.publicPost(id))
                }
                .onChange(of: model.requestedSearchPost, initial: true) { _, id in
                    guard let id else { return }
                    model.requestedSearchPost = nil
                    guard model.searchablePost(id) != nil else {
                        model.notice = "This post is no longer available."
                        return
                    }
                    onOpen(.searchPost(id))
                }
                .onChange(of: model.requestedSharedPost, initial: true) { _, shared in
                    guard let shared else { return }
                    model.requestedSharedPost = nil
                    onOpen(.sharedPost(shared))
                }
                .onChange(of: model.requestedProfile, initial: true) { _, name in
                    guard let name else { return }
                    model.requestedProfile = nil
                    onOpen(.profile(name))
                }
                .onChange(of: model.requestedSharedRoom, initial: true) { _, room in
                    if let room { onSharedRoom(room) }
                }
        }
    }

    private func handleSharedRoom(_ room: String) {
        let targetPost = model.requestedPost
        model.requestedSharedRoom = nil
        model.requestedPost = nil
        model.activeSharedRoom = room
        path = NavigationPath()
        model.feed = .following
        if let targetPost {
            open(.post(targetPost))
        }
    }

    private func openPublishedPost() {
        model.clearComposerDraft()
        guard let id = publishedPost else { return }
        publishedPost = nil
        open(.post(id))
        Task { try? await model.loadFollowing() }
    }

    /// A Totality username never has a dot, and a Bluesky handle always does, so a Bluesky author's
    /// profile opens as their read-only Bluesky page wherever it's tapped.
    func open(_ route: Route) {
        if case .profile(let name) = route, name.contains(".") {
            path.append(Route.blueskyProfile(name))
        } else {
            path.append(route)
        }
    }

    func openStories(_ author: String) {
        let rings = model.storyRings
        guard let ring = rings.first(where: { $0.author.lowercased() == author.lowercased() }) else { return }
        watching = StoryWatch(rings: rings, author: ring.author)
    }

    /// One screen back. The hidden navigation bar turns off the system's own swipe, so this replaces it.
    func back() {
        model.onManualNavigation?()
        if !path.isEmpty { path.removeLast() }
    }

    /// A tab in the bottom bar: the + opens the composer, the others become the screen showing.
    func select(_ picked: SocialTab) {
        model.onManualNavigation?()
        switch picked.destination(me: model.me) {
        case .show(.search): open(.findPeople)
        case .show(.saved): open(.saved)
        case .show(.profile): if let me = model.me { open(.profile(me)) }
        case .show: path = NavigationPath()
        case .compose: composing = true
        case nil: break
        }
    }

    #if DEBUG
    /// `-show social -at PAGE`, on made-up data.
    private func openDebugPage() {
        guard let page = model.debugPage else { return }
        model.debugPage = nil
        model.sampleScreen = page
        switch page {
        case "soc-following": model.feed = .following
        case "soc-friends": model.feed = .following; friendsOnly = true
        case "profile", "m-follow", "m-profile": open(.profile("ana_reyes"))
        case "profile-me": if let me = model.me { open(.profile(me)) }
        case "follows": if let me = model.me { open(.people(me, followers: true)) }
        case "saved": open(.saved)
        case "findpeople": open(.findPeople)
        case "tag": open(.tag("wasatch"))
        case "soc-privacy": showingPrivacy = true
        case "soc-blockedgroups": sampleBlockedGroups = true
        case "compose": composing = true
        case "post", "article": if let post = model.forYou.first { open(.post(post.id)) }
        case "m-post": sampleMenu = model.forYou.first
        case "story": if let ring = model.storyRings.first(where: { $0.author == "ana_reyes" }) { watching = StoryWatch(rings: model.storyRings, author: ring.author) }
        case "story-new": newStory = true
        default: break
        }
    }
    #endif

    /// The same front header as Mail and Messages: the title, then the page's own buttons.
    private var header: some View {
        HStack(spacing: Space.s2) {
            ScreenTitle("Social")
            Spacer(minLength: 0)
            HeaderButton("New post", systemImage: "plus") { select(.newPost) }
            HeaderButton("Find people", systemImage: "magnifyingglass") { select(.search) }
            HeaderButton("Your profile", systemImage: "person") { select(.profile) }
                .disabled(model.me == nil)
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s1)
    }

    private var feedPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                FilterPill("For You", isSelected: model.feed == .forYou) { show(.forYou, friends: false) }
                FilterPill("Following", isSelected: model.feed == .following && !friendsOnly) { show(.following, friends: false) }
                FilterPill("Friends", isSelected: model.feed == .following && friendsOnly) { show(.following, friends: true) }
            }
            .padding(.vertical, Space.s1)
        }
        .scrollClipDisabled()
    }

    private func show(_ feed: SocialModel.Feed, friends: Bool) {
        model.onManualNavigation?()
        model.activeSharedRoom = nil
        model.feed = feed
        friendsOnly = friends
    }

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                SteadyTop(feedBanners, page: [model.feed == .following, friendsOnly]) { banners in
                    LazyVStack(alignment: .leading, spacing: Space.s4) {
                        Color.clear.frame(height: 0).id("top")
                        if let failure = banners.failure {
                            FailedRefreshCard(hasSaved: !visiblePosts.isEmpty, failure, refresher: model.feedRefresher)
                        }
                        if model.me != nil {
                            StoryRowView(model: model, onOpen: openStories) { newStory = true }
                        }
                        feedPills
                        feedContent(banners)
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s4)
            }
            .topScrollFade()
            .pullsToRefresh(with: model.feedRefresher)
            .overlay(alignment: .top) {
                if model.newPostsWaiting {
                    HeaderPill("New posts", isProminent: true) {
                        withMotion(Motion.smooth) { proxy.scrollTo("top", anchor: .top) }
                        Task { await model.refresh() }
                    }
                    .padding(.top, Space.s2)
                }
            }
        }
    }

    private var visiblePosts: [SocialPost] {
        model.feed == .following ? visibleFollowing : visibleForYou
    }

    private var isOffline: Bool {
        model.phase == .offline || model.feedRefresher.problem == Refresher.offlineLine
    }

    private var feedFailure: String? {
        if case .failed(let message) = model.phase { return message }
        if case .unavailable = model.phase { return nil }
        guard model.feedRefresher.problem != Refresher.offlineLine else { return nil }
        return model.feedRefresher.problem
    }

    /// What may appear above the posts. A change waits until the feed is at its top.
    private struct FeedBanners: Equatable {
        var failure: String?
        var offline: Bool
        var friendsFailed: Bool
        var bluesky: String?
    }

    private var feedBanners: FeedBanners {
        FeedBanners(failure: feedFailure, offline: isOffline,
                    friendsFailed: model.feed == .following && model.friendsFailed,
                    bluesky: model.feed == .forYou && model.blueskyOn ? model.blueskyProblem : nil)
    }

    @ViewBuilder
    private func feedContent(_ banners: FeedBanners) -> some View {
        switch model.phase {
        case _ where feedFailure != nil && visiblePosts.isEmpty:
            EmptyView()
        case .loading where visiblePosts.isEmpty:
            PageShape(.cards)
        case .unavailable(let message):
            ProblemView(systemImage: "person.crop.circle.badge.exclamationmark", title: "Sign in to use Social", detail: message, retry: nil)
                .frame(maxWidth: .infinity)
        default:
            if banners.offline {
                OfflineLine()
            } else if banners.friendsFailed {
                StateBanner(SocialModel.friendsFailedLine) {
                    Task { await model.refresh() }
                }
            }
            if let problem = banners.bluesky {
                Text(problem)
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            feedPosts
        }
    }

    @ViewBuilder
    private var feedPosts: some View {
        let following = model.feed == .following
        let posts = visiblePosts

        if posts.isEmpty && (isOffline || (following && model.friendsFailed)) {
            // The line above already says why there's nothing here.
            EmptyView()
        } else if posts.isEmpty && model.isLoading {
            PageShape(.cards)
        } else if posts.isEmpty && friendsOnly {
            EmptyFeed(
                systemImage: "lock", title: "No friends' posts yet",
                detail: "Friends and Close friends posts are end-to-end encrypted."
            )
        } else if posts.isEmpty {
            if following {
                EmptyCard("No posts yet", systemImage: "person.badge.plus") {
                    HeaderPill("Find people", isProminent: true) { select(.search) }
                }
            } else {
                EmptyFeed(
                    systemImage: "sparkles", title: "No new posts yet",
                    detail: model.tag.map { "No new posts tagged #\($0)." }
                )
            }
        } else {
            ForEach(posts) { post in
                PostTile(
                    model: model,
                    post: post,
                    onAuthor: { open(.profile(post.author)) },
                    onOpen: { open(.post(post.id)) }
                )
                .onAppear { if !following { model.didShow(post) } }
                .task { await model.preloadVideo(after: post.id, in: posts) }
                .id("\(model.feed.rawValue)-\(post.id.uuidString)")
            }
        }
    }

    private var visibleForYou: [SocialPost] { model.mixedForYou }
    private var visibleFollowing: [SocialPost] {
        let base = model.followingPosts(friendsOnly: friendsOnly)
        if let room = model.activeSharedRoom {
            return base.filter { $0.room == room }
        }
        return base
    }

}

/// A grid of post cards, with two staggered columns on the feed and My Profile.
struct PostGrid: View {
    enum Layout {
        case feed, ownProfile, otherProfile
    }

    let model: SocialModel
    let posts: [SocialPost]
    let photos: [String: Data]
    var layout = Layout.feed
    let onShow: (SocialPost) -> Void
    let onOpen: (SocialPost) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder
    var body: some View {
        if layout != .feed && typeSize.isAccessibilitySize {
            LazyVStack(spacing: Space.s3) {
                ForEach(posts) { card($0) }
            }
            .padding(.horizontal, layout == .otherProfile ? Space.s4 : 0)
        } else if layout == .otherProfile {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s1, alignment: .top), count: 3),
                      alignment: .leading, spacing: Space.s1) {
                ForEach(posts) { card($0) }
            }
        } else {
            let gap = layout == .ownProfile ? Metric.tileItemGap : Space.s3
            HStack(alignment: .top, spacing: gap) {
                ForEach(0..<2, id: \.self) { column in
                    LazyVStack(spacing: gap) {
                        ForEach(Array(posts.enumerated()).filter { $0.offset % 2 == column }.map(\.element)) { post in
                            card(post)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func card(_ post: SocialPost) -> some View {
        if !model.deletedPostIDs.contains(post.id), model.setAside?.post.id != post.id {
            Group {
                if layout == .otherProfile, !typeSize.isAccessibilitySize, let photo = post.photos.first, post.video == nil {
                    Button { onOpen(post) } label: {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { PostPhoto(model: model, item: photo.gridPhoto, side: 600) }
                            .clipShape(RoundedRectangle(cornerRadius: Space.s1))
                    }.buttonStyle(SoftPress()).accessibilityLabel(post.headline.isEmpty ? "Photo" : post.headline)
                } else {
                    GridCard(model: model, post: post, layout: layout) { onOpen(post) }
                }
            }
            .modifier(PostHold(model: model, post: post))
            .task(id: post.id) { await model.checkEditing(post) }
            .onAppear { onShow(post) }
        }
    }
}

/// One post in the grid: its headline, the start of its text, who wrote it and its likes.
struct GridCard: View {
    let model: SocialModel
    let post: SocialPost
    var layout = PostGrid.Layout.feed
    let action: () -> Void
    @State private var showingVersions = false
    @AppStorage(LikeCountsPreference.key) private var hideEverywhere = false

    var body: some View {
        let theme = Theme.current
        let profileCard = layout != .feed
        let compact = layout == .otherProfile
        let radius = compact ? Radius.sm : (profileCard ? Radius.tile : Radius.md)
        let padding = compact ? Space.s1 : (profileCard && !post.media.isEmpty ? Space.s2 : Space.s3)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(alignment: .leading, spacing: Space.s1) {
            VStack(alignment: .leading, spacing: Space.s2) {
                if !post.media.isEmpty { GridCover(model: model, post: post, portrait: compact) }
                if let by = post.repostedBy { RepostedLine(by: by, me: model.me) }
                if post.audience != .everyone { AudienceTag(audience: post.audience) }
                if let title = post.title, !title.isEmpty {
                    Text(title).font(post.isArticle && !profileCard ? .system(.title3, design: .serif, weight: .bold) : Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color).lineLimit(3)
                    if post.isArticle {
                        ArticleFeedSummary(post: post)
                    } else if !post.body.isEmpty {
                        Text(post.body).font(Typeface.caption).foregroundStyle(theme.textSecondary.color).lineLimit(4)
                    }
                } else if !post.body.isEmpty || post.media.isEmpty {
                    Text(post.body).font(profileCard && !post.media.isEmpty ? Typeface.caption : Typeface.body)
                        .foregroundStyle(theme.textPrimary.color).lineLimit(post.media.isEmpty ? 8 : 3)
                }
                if post.bluesky != nil { Text("Bluesky").font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                TagLine(model: model, tags: post.tags)
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: 0) {
                        if let group = post.groupName {
                            Text(group).font(Typeface.micro.weight(.semibold)).foregroundStyle(theme.textPrimary.color)
                        }
                        Text((post.groupName == nil ? "" : "by ") + Handle.display(post.author))
                    }
                    .lineLimit(1)
                    Spacer(minLength: Space.s1)
                    Label(LikeText.count(post, hideEverywhere: hideEverywhere), systemImage: post.liked ? "heart.fill" : "heart")
                        .labelStyle(.titleAndIcon)
                }
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
            }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: shape)
            .contentShape(shape)
            .likesOnDoubleTap(onOpen: action) { Task { await model.like(post) } }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the post. Double tap likes it.")
            if post.edited {
                PostHistoryButton(inline: false, ink: theme.textSecondary.color) { showingVersions = true }
                    .padding(.horizontal, padding)
                    .sheet(isPresented: $showingVersions) { PostVersionsView(model: model, post: post) { showingVersions = false } }
            }
        }
    }
}

/// "Maya Chen reposted" above a post that's in a feed or profile because someone reposted it.
struct RepostedLine: View {
    let by: Reposter
    let me: String?

    var body: some View {
        Label(by.line(me: me), systemImage: "arrow.2.squarepath")
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
    }
}

/// The repost button with its count, which undoes a repost when pressed again. On your own post, and on
/// anything that isn't public, there's nothing to press: it only shows how many reposted yours.
struct RepostControl: View {
    let model: SocialModel
    let post: SocialPost

    var body: some View {
        let theme = Theme.current
        if post.canRepost(by: model.me) {
            Button { Task { await model.toggleRepost(post) } } label: {
                Label(post.reposts == 0 ? "Repost" : "\(post.reposts)", systemImage: "arrow.2.squarepath")
                    .labelStyle(RepostLabelStyle(iconOnly: post.reposts == 0))
                    .lineLimit(1)
                    .foregroundStyle(post.reposted ? theme.accent.color : theme.textSecondary.color)
            }
            .accessibilityLabel(post.reposted ? "Undo repost" : "Repost")
            .accessibilityValue(post.reposts == 1 ? "1 repost" : "\(post.reposts) reposts")
        } else if post.reposts > 0 {
            Label("\(post.reposts)", systemImage: "arrow.2.squarepath")
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityLabel(post.reposts == 1 ? "1 repost" : "\(post.reposts) reposts")
        }
    }
}

/// "Repost" is the icon alone when there's no count yet; the accessibility label still says it.
private struct RepostLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            HStack(spacing: Space.s1) { configuration.icon; configuration.title }
        }
    }
}

/// Who can see a post, with the lock for the encrypted two.
struct AudienceTag: View {
    let audience: Audience
    var asPill = false

    var body: some View {
        let theme = Theme.current
        if asPill {
            Label(audience.name, systemImage: audience.systemImage)
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, Space.s2)
                .padding(.vertical, Space.s1)
                .background(theme.highlight.color, in: Capsule())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(audience.label)
        } else {
            Label(audience.name, systemImage: audience.systemImage)
                .font(Typeface.micro)
                .foregroundStyle(audience.isEncrypted ? theme.success.color : theme.textSecondary.color)
                .accessibilityLabel(audience.label)
        }
    }
}

/// The loading state: soft blank cards in the grid's shape, never a spinner over everything.
/// Two tile shapes while posts load: one column, like the timeline they stand in for.
struct LoadingGrid: View {
    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s5) {
            ForEach([true, false], id: \.self) { tall in
                VStack(alignment: .leading, spacing: Space.s3) {
                    RoundedRectangle(cornerRadius: Radius.sm).fill(theme.highlight.color)
                        .aspectRatio(tall ? 4.0 / 5.0 : 3.0, contentMode: .fit)
                    HStack(spacing: Space.s3) {
                        Circle().fill(theme.highlight.color).frame(width: Space.s6, height: Space.s6)
                        Capsule().fill(theme.highlight.color).frame(height: Space.s2).padding(.trailing, Space.s8)
                    }
                }
                .padding(Space.s3)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            }
        }
        .padding(.horizontal, Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityLabel("Loading posts")
    }
}

struct EmptyFeed: View {
    let systemImage: String
    let title: String
    var detail: String? = nil

    var body: some View {
        EmptyCard(title, systemImage: systemImage, detail: detail)
    }
}

struct ProblemView: View {
    let systemImage: String
    let title: String
    let detail: String
    let retry: (() -> Void)?

    var body: some View {
        Group {
            if let retry {
                ProblemCard(title, systemImage: systemImage, detail: detail) {
                    HeaderPill("Try again", isProminent: true, action: retry)
                }
            } else {
                ProblemCard(title, systemImage: systemImage, detail: detail)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// A short note at the bottom after something didn't go through. It leaves after a few seconds.
struct NoticeBanner: View {
    @Binding var text: String?

    var body: some View {
        if let text {
            StateBanner(text, systemImage: "info.circle")
                .padding(Space.s4)
                .onTapGesture { self.text = nil }
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled, self.text == text else { return }
                    self.text = nil
                }
        }
    }
}

extension View {
    /// The notice at the bottom of this screen. Each screen carries its own, so on the tab screens it
    /// lands above the bottom bar, and on pushed screens (no bar) at the usual bottom spot.
    func noticeBanner(_ text: Binding<String?>) -> some View {
        overlay(alignment: .bottom) { NoticeBanner(text: text) }
    }

    /// Social draws its own headers, so the system bar is hidden where there is one.
    func hidesNavigationBar() -> some View {
        #if os(iOS)
        toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }
}

private struct ArticleFeedSummary: View {
    let post: SocialPost

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            if let subtitle = post.articleSubtitle, !subtitle.isEmpty {
                Text(subtitle).font(Typeface.caption).lineLimit(3)
            }
            Label("\(post.readingMinutes) min read", systemImage: "book")
                .font(Typeface.micro)
        }
        .foregroundStyle(Theme.current.textSecondary.color)
    }
}
