import SwiftUI
import TotalityCore
import TotalityUI

/// Where Social opens: For You shows public posts, and Following shows posts from people you follow,
/// newest first, with Friends and Close-friends posts mixed in (the approved canvas, issue 149).
public struct SocialHomeView: View {
    @Bindable var model: SocialModel
    let onClose: () -> Void
    @State private var path = NavigationPath()
    @State private var composing = false
    @State private var publishedPost: UUID?
    @State private var readsOnly = false
    @State private var tab = SocialTab.feed
    @State private var newStory = false
    /// The stories open in the viewer, taken when it opened, and whose to start with.
    @State private var watching: StoryWatch?

    public init(model: SocialModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
    }

    enum Route: Hashable {
        case post(UUID)
        case profile(String)
        /// Someone's Followers (or Following) list.
        case people(String, followers: Bool)
    }

    public var body: some View {
        NavigationStack(path: $path) {
            tabScreen
            .background(Backdrop().ignoresSafeArea())
            // Inside the tab bar's inset, so the note sits just above the bar rather than over it.
            .noticeBanner($model.notice)
            // Swiping in from the left edge goes back to the app's home, as in every other module.
            .edgeSwipeBack(onClose)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SocialTabBar(selected: tab, feedTitle: model.feed.name, me: model.me, onSelect: select)
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .post(let id): PostDetailView(model: model, id: id, open: open)
                        .edgeSwipeBack(back)
                case .profile(let name): SocialProfileView(model: model, username: name, open: open)
                        .edgeSwipeBack(back)
                        .noticeBanner($model.notice)
                case .people(let name, let followers): FollowListView(model: model, username: name, followers: followers, open: open)
                        .edgeSwipeBack(back)
                        .noticeBanner($model.notice)
                }
            }
            .hidesNavigationBar()
        }
        // Any #tag link, in a post's text or on a card, opens that tag's posts.
        .environment(\.openURL, OpenURLAction { url in
            guard let name = PostTags.tag(from: url) else { return .systemAction }
            model.showTag(name)
            return .handled
        })
        // A tapped tag leaves the post or profile it was tapped in and shows the feed filtered to it.
        .onChange(of: model.tagRequests) { _, _ in
            path = NavigationPath()
            tab = .feed
            watching = nil
        }
        .sheet(isPresented: $composing, onDismiss: openPublishedPost) {
            ComposeView(model: model, onPublished: { post in
                publishedPost = post.id
                composing = false
            }) { composing = false }
        }
        .onChange(of: model.requestsStoryComposer) { _, requested in
            guard requested else { return }
            model.requestsStoryComposer = false
            newStory = true
        }
        .sheet(isPresented: $newStory) { StoryComposer(model: model) { newStory = false } }
        .storyCover(item: $watching) { watch in
            StoryViewer(model: model, rings: watch.rings, start: watch.author) { watching = nil }
        }
        .onChange(of: model.requestedStories, initial: true) { _, author in
            guard let author else { return }
            model.requestedStories = nil
            openStories(author)
        }
        .task { if model.phase == .loading { await model.load() } }
        .onDisappear { Task { await model.flushShown() } }
        .onChange(of: model.homeRequest, initial: true) { _, request in
            guard let request else { return }
            model.homeRequest = nil
            switch request {
            case .compose: composing = true
            case .search: tab = .search
            }
        }
        .onChange(of: model.requestedPost, initial: true) { _, id in
            guard let id else { return }
            model.requestedPost = nil
            open(.post(id))
        }
        .onChange(of: model.requestedProfile, initial: true) { _, name in
            guard let name else { return }
            model.requestedProfile = nil
            open(.profile(name))
        }
    }

    private func openPublishedPost() {
        guard let id = publishedPost else { return }
        publishedPost = nil
        open(.post(id))
        Task { try? await model.loadFollowing() }
    }

    func open(_ route: Route) { path.append(route) }

    func openStories(_ author: String) {
        let rings = model.storyRings
        guard let ring = rings.first(where: { $0.author.lowercased() == author.lowercased() }) else { return }
        watching = StoryWatch(rings: rings, author: ring.author)
    }

    /// One screen back. The hidden navigation bar turns off the system's own swipe, so this replaces it.
    func back() { if !path.isEmpty { path.removeLast() } }

    /// A tab in the bottom bar: the + opens the composer, the others become the screen showing.
    func select(_ picked: SocialTab) {
        switch picked.destination(me: model.me) {
        case .show(let next): tab = next
        case .compose: composing = true
        case nil: break
        }
    }

    @ViewBuilder
    private var tabScreen: some View {
        switch tab {
        case .feed, .newPost:
            VStack(spacing: 0) {
                header
                content
            }
        case .search:
            PeopleSearchView(model: model) { name in open(.profile(name)) }
        case .saved:
            SavedPostsView(model: model, open: open)
        case .profile:
            if let me = model.me { SocialProfileView(model: model, username: me, open: open, isTab: true) }
        }
    }

    private var header: some View {
        ModuleHeader("Social", backTitle: "Back to home", onBack: onClose) {
            HeaderButton("Add to story", systemImage: "plus") { newStory = true }
                .disabled(model.me == nil)
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    private var feedControls: some View {
        HStack(spacing: Space.s2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                    ForEach(SocialModel.Feed.allCases) { feed in
                        FeedTab(title: feed.name, isSelected: model.feed == feed) { model.feed = feed }
                    }
                }
                .padding(.horizontal, Space.s1)
            }
            AskTotalityButton(context: AIAskContext(id: "social.home", module: .social, title: "Social"))
        }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metric.tileGap) {
                if model.me != nil {
                    StoryRowView(model: model, onOpen: openStories) { newStory = true }
                }
                feedControls
                feedContent
            }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s3)
        }
        .refreshable { await model.refresh() }
    }

    @ViewBuilder
    private var feedContent: some View {
        switch model.phase {
        case .loading where model.posts.isEmpty:
            FeedLoadingCard()
        case .failed(let message) where model.posts.isEmpty:
            ProblemView(systemImage: "exclamationmark.triangle", title: "Social didn't load", detail: message) {
                Task { await model.refresh() }
            }
            .frame(maxWidth: .infinity)
        case .unavailable(let message):
            ProblemView(systemImage: "person.crop.circle.badge.exclamationmark", title: "Sign in to use Social", detail: message, retry: nil)
                .frame(maxWidth: .infinity)
        default:
            if model.phase == .offline { OfflineLine { Task { await model.refresh() } } }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                    FilterPill("All posts", isSelected: !readsOnly) { readsOnly = false }
                    FilterPill("Reads", isSelected: readsOnly) { readsOnly = true }
                }
                .padding(Space.s1)
            }
            .scrollClipDisabled()
            if model.feed == .forYou, !model.tags.isEmpty || model.tag != nil { tagChips }
            feedPosts
        }
    }

    @ViewBuilder
    private var feedPosts: some View {
        let following = model.feed == .following
        let posts = following ? visibleFollowing : visibleForYou

        if posts.isEmpty && model.isLoading {
            FeedLoadingCard()
        } else if posts.isEmpty && readsOnly {
            emptyReads(following: following)
        } else if posts.isEmpty {
            if following {
                EmptyFeed(
                    systemImage: "person.badge.plus", title: "No posts here yet",
                    detail: "Posts from people you follow will show up here, newest first. Find people in For You or Search."
                )
            } else {
                EmptyFeed(
                    systemImage: "sparkles", title: "No new posts yet",
                    detail: model.tag.map { "No new posts tagged #\($0)." }
                        ?? "New public posts will show up here. You can also start a post of your own."
                )
            }
        } else {
            ForEach(posts) { post in
                FeedPostCard(
                    model: model,
                    post: post,
                    previewsMedia: !following,
                    onAuthor: { open(.profile(post.author)) },
                    onOpen: { open(.post(post.id)) }
                )
                .onAppear { if !following { model.didShow(post) } }
                .id("\(model.feed.rawValue)-\(post.id.uuidString)")
            }
        }
    }

    private func emptyReads(following: Bool) -> some View {
        VStack(spacing: Space.s2) {
            EmptyFeed(
                systemImage: "doc.text", title: "No articles here yet",
                detail: following
                    ? "Articles from people you follow will show up here."
                    : model.tag.map { "No articles tagged #\($0)." } ?? "New public articles will show up here."
            )
            if following {
                HeaderPill("Explore articles", systemImage: "sparkles") { model.feed = .forYou }
            } else if let write = model.onWriteArticle {
                HeaderPill("Write an article", systemImage: "square.and.pencil", action: write)
            }
        }
    }

    private var visibleForYou: [SocialPost] { readsOnly ? model.forYou.filter(\.isArticle) : model.forYou }
    private var visibleFollowing: [SocialPost] { readsOnly ? model.following.filter(\.isArticle) : model.following }

    /// The top tags, plus the one being filtered when a tapped #tag isn't among them.
    private var chipTags: [String] {
        guard let tag = model.tag, !model.tags.contains(tag) else { return model.tags }
        return [tag] + model.tags
    }

    private var tagChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                FilterPill("All", isSelected: model.tag == nil) { model.tag = nil }
                ForEach(chipTags, id: \.self) { tag in
                    FilterPill("#" + tag, isSelected: model.tag == tag) { model.tag = tag }
                }
            }
            .padding(.vertical, Space.s2)
            .padding(.horizontal, Space.s1)
        }
    }
}

/// A feed selector, underlined in the accent when it's the one showing.
private struct FeedTab: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            Text(title)
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
                .foregroundStyle(isSelected ? theme.textPrimary.color : theme.textSecondary.color)
                .fixedSize()
                .padding(.horizontal, Space.s2)
                .padding(.vertical, Space.s1)
                .overlay(alignment: .bottom) {
                    if isSelected { Capsule().fill(theme.accent.color).frame(height: Metric.selectionOutline).offset(y: Space.s1) }
                }
                .frame(minHeight: Metric.headerButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

    private func card(_ post: SocialPost) -> some View {
        GridCard(model: model, post: post, layout: layout) { onOpen(post) }
            .onAppear { onShow(post) }
    }
}

/// One post in the grid: its headline, the start of its text, who wrote it and its likes.
struct GridCard: View {
    let model: SocialModel
    let post: SocialPost
    var layout = PostGrid.Layout.feed
    let action: () -> Void
    @AppStorage(LikeCountsPreference.key) private var hideEverywhere = false

    var body: some View {
        let theme = Theme.current
        let profileCard = layout != .feed
        let compact = layout == .otherProfile
        let radius = compact ? Radius.sm : (profileCard ? Radius.tile : Radius.md)
        let padding = compact ? Space.s1 : (profileCard && !post.media.isEmpty ? Space.s2 : Space.s3)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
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
            TagLine(model: model, tags: post.tags)
            HStack {
                Text(Handle.display(post.author)).lineLimit(1)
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
    }
}

/// A feed card places the audience with the author, then leads with media or text.
private struct FeedPostCard: View {
    let model: SocialModel
    let post: SocialPost
    let previewsMedia: Bool
    let onAuthor: () -> Void
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            if let by = post.repostedBy { RepostedLine(by: by, me: model.me) }
            authorRow
            if post.media.isEmpty {
                postText
                actions
            } else {
                if previewsMedia {
                    FeedMediaPreview(model: model, post: post)
                        .likesOnDoubleTap(onOpen: onOpen, onLike: like)
                } else {
                    PostMediaView(model: model, post: post, photoHeight: post.isArticle ? Space.s8 * 3 : Space.s8 * 4)
                }
                actions
                if post.title != nil || post.isArticle || !post.body.isEmpty { postText }
            }
            TagLine(model: model, tags: post.tags)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private var authorRow: some View {
        let theme = Theme.current
        let ring = model.ring(for: post.author)
        let timestamp = post.date.formatted(.relative(presentation: .numeric))
        let handle = Handle.display(post.author)
        return HStack(spacing: Space.s2) {
            if let ring {
                Button {
                    model.requestedStories = post.author
                } label: {
                    StoryFace(photo: model.photos[post.author], name: post.displayName, ring: ring, diameter: Space.s6)
                }
                .buttonStyle(SoftPress())
            } else {
                Button(action: onAuthor) {
                    PersonFace(photo: model.photos[post.author], name: post.displayName, diameter: Space.s6 + Space.s1)
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel("Open \(post.displayName)'s profile")
            }
            Button(action: onAuthor) {
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(post.displayName)
                        .font(Typeface.tileRow.weight(.medium))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    ViewThatFits(in: .horizontal) {
                        Text("\(handle) · \(timestamp)")
                            .fixedSize(horizontal: true, vertical: false)
                        Text(timestamp)
                    }
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .accessibilityLabel("\(handle), \(timestamp)")
                }
            }
            .buttonStyle(SoftPress())
            .frame(maxWidth: .infinity, alignment: .leading)
            AudienceTag(audience: post.audience, asPill: true)
            PostMoreMenu(model: model, post: post)
        }
    }

    private var postText: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            if let title = post.title, !title.isEmpty {
                Text(title)
                    .font(post.isArticle ? Typeface.title : Typeface.headline)
                    .lineLimit(previewsMedia ? 3 : nil)
            }
            if post.isArticle {
                ArticleFeedSummary(post: post)
            } else if !post.body.isEmpty {
                Text(post.body)
                    .font(post.media.isEmpty ? Typeface.title : Typeface.tileRow)
                    .lineLimit(previewsMedia ? (post.media.isEmpty ? 8 : 3) : 10)
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .likesOnDoubleTap(onOpen: onOpen, onLike: like)
    }

    private var actions: some View {
        PostPlainActions(model: model, post: post, onComments: onOpen, inFeed: true)
    }

    private func like() {
        Task { await model.like(post) }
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

private struct FeedLoadingCard: View {
    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            ProgressView()
                .tint(theme.accent.color)
                .accessibilityHidden(true)
            Text("Loading posts…")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// The loading state: soft blank cards in the grid's shape, never a spinner over everything.
struct LoadingGrid: View {
    var body: some View {
        let theme = Theme.current
        HStack(alignment: .top, spacing: Space.s3) {
            ForEach([[200.0, 120.0], [140.0, 180.0]], id: \.self) { heights in
                VStack(spacing: Space.s3) {
                    ForEach(heights, id: \.self) { height in
                        VStack(alignment: .leading, spacing: Space.s2) {
                            RoundedRectangle(cornerRadius: Radius.sm).fill(theme.highlight.color).frame(height: height)
                            Capsule().fill(theme.highlight.color).frame(height: Space.s2).padding(.trailing, Space.s6)
                        }
                        .padding(Space.s3)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    }
                }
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
    let detail: String

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            Image(systemName: systemImage)
                .font(Typeface.title)
                .foregroundStyle(theme.accent.color)
                .frame(width: Space.s8, height: Space.s8)
                .neumorphic(.raised, in: Circle())
            Text(title).font(Typeface.title).foregroundStyle(theme.textPrimary.color)
            Text(detail).font(Typeface.body).foregroundStyle(theme.textSecondary.color).multilineTextAlignment(.center)
        }
        .padding(.top, Space.s7)
        .padding(.horizontal, Space.s5)
        .frame(maxWidth: .infinity)
    }
}

struct ProblemView: View {
    let systemImage: String
    let title: String
    let detail: String
    let retry: (() -> Void)?

    var body: some View {
        VStack(spacing: Space.s4) {
            EmptyFeed(systemImage: systemImage, title: title, detail: detail)
            if let retry { HeaderPill("Try again", isProminent: true, action: retry) }
            Spacer()
        }
    }
}

struct OfflineLine: View {
    let retry: () -> Void

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Image(systemName: "wifi.slash").foregroundStyle(theme.textSecondary.color)
            Text("You're offline. Showing posts already on this phone.").font(Typeface.caption).foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: 0)
            Button("Retry", action: retry).font(Typeface.callout).foregroundStyle(theme.accent.color)
        }
        .padding(Space.s3)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

/// A short note at the bottom after something didn't go through. It leaves after a few seconds.
struct NoticeBanner: View {
    @Binding var text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(Typeface.callout)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .padding(Space.s4)
                .onTapGesture { self.text = nil }
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(4))
                    self.text = nil
                }
                .accessibilityAddTraits(.isStaticText)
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
