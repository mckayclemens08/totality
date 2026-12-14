import SwiftUI
import TotalityCore
import TotalityUI

/// "Add to Contacts" on someone's profile (issue 205, section 5): keeps a private, sealed card linked to their
/// handle in Contacts, through the registry. It never changes their profile.
struct AddToContactsButton: View {
    let maker: any ContactMaker
    let username: String
    let displayName: String?
    @State private var isIn = false
    @State private var failed = false

    var body: some View {
        HeaderPill(isIn ? "In Contacts" : (failed ? "Try again" : "Add to Contacts"), systemImage: isIn ? "checkmark" : "person.crop.circle.badge.plus", iconOnly: true) {
            Task {
                do {
                    _ = try await maker.addContact(username: username, displayName: displayName)
                    isIn = true
                    failed = false
                } catch {
                    failed = true
                }
            }
        }
        .disabled(isIn)
        .task(id: username) { isIn = await maker.hasContact(username: username) }
    }
}

/// Someone's profile: the one public profile (owner, 2026-11-17). Photo, name, @handle, bio, counts,
/// Follow, and their posts. On your own, Close friends is here too.
struct SocialProfileView: View {
    let model: SocialModel
    let username: String
    let open: (SocialHomeView.Route) -> Void
    /// Your own profile shown as the Profile tab, where there is nothing to go back to.
    var isTab = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var refresher = Refresher()
    @State private var profile: SocialProfile?
    @State private var fetched: [SocialPost] = []
    @State private var postsLoaded = false
    @State private var problem: String?
    /// Whether the server may have older posts than the ones shown.
    @State private var hasMore = false
    @State private var loadingMore = false
    @State private var busy = false
    @State private var confirmingUnfollow = false
    @State private var editingCloseFriends = false
    @State private var reporting = false
    @State private var editingBackground = false
    @State private var backgroundImage: CGImage?
    @State private var loadedBackgroundKey: String?
    @State private var backgroundFailed = false
    @State private var backgroundRetry = 0
    @State private var confirmingBlock = false
    @State private var showingSettings = false
    /// Posts is everything in time order, each in its own form; Media is the photo and video grid; Articles
    /// only articles; Saved, on your own profile only (approved redesign, 2026-12-05).
    private enum Tab: String, CaseIterable {
        case posts = "Posts", media = "Media", articles = "Articles", saved = "Saved"

        var symbol: String {
            switch self {
            case .posts: "square.and.pencil"
            case .media: "photo.on.rectangle"
            case .articles: "doc.text"
            case .saved: "bookmark"
            }
        }

        func includes(_ post: SocialPost) -> Bool {
            switch self {
            case .posts, .saved: true
            case .media: post.repostedBy == nil && !post.isArticle && (post.video != nil || !post.photos.isEmpty)
            case .articles: post.repostedBy == nil && post.isArticle
            }
        }
    }

    @State private var tab = Tab.posts
    @State private var pagingFailed = false

    private var posts: [SocialPost] { postsLoaded ? fetched : (model.cachedPosts(by: username) ?? []) }
    private var hasPosts: Bool { postsLoaded || model.cachedPosts(by: username) != nil }
    private var shownPosts: [SocialPost] { posts.filter(tab.includes) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let profile {
                    header(profile)
                        .padding(.horizontal, Space.s4)
                    RefreshStatusLine(refresher)
                    profileTabs
                    profilePosts(profile)
                } else if let problem {
                    ProblemView(systemImage: "person.crop.circle.badge.questionmark", title: "This profile didn't open", detail: problem) {
                        Task { await load() }
                    }
                    .padding(.horizontal, Space.s4)
                } else {
                    loading("Loading profile…")
                }
            }
            .padding(.bottom, isTab ? SocialTabBar.scrollBottomPadding : Space.s4)
            // The cover runs to the screen's edges and fades into the page, with no card around it.
            .background(alignment: .top) {
                if profile != nil {
                    cover.frame(height: Self.coverHeight + Self.coverOverscroll).offset(y: -Self.coverOverscroll)
                }
            }
        }
        .topScrollFade(after: Self.coverHeight - Space.s8)
        // Pinned above the scroll, as glass buttons with no band behind them (redesign).
        .safeAreaInset(edge: .top, spacing: 0) {
            navigationRow(profile)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
        }
        .background(Backdrop().ignoresSafeArea())
        .hidesNavigationBar()
        .pullsToRefresh(with: refresher)
        .task(id: username) {
            refresher.add("profile") { await load(reportProblem: false) }
            await load()
        }
        .onDisappear { refresher.remove("profile") }
        .task(id: "\(username)/\(profile?.backgroundKey ?? "")/\(model.backgroundStore != nil)/\(backgroundRetry)") { await loadBackground() }
        .sheet(isPresented: $editingBackground, onDismiss: { Task { await load() } }) {
            if let store = model.backgroundStore, let profile {
                ProfileBackgroundEditor(store: store, key: profile.backgroundKey, name: profile.name) {
                    self.profile?.backgroundKey = $0
                }
            }
        }
        .confirmationDialog("Unfollow \(Handle.display(username))?", isPresented: $confirmingUnfollow, titleVisibility: .visible) {
            Button("Unfollow", role: .destructive) { Task { await follow(false) } }
        } message: {
            Text("Their posts leave your Following. If you were friends, they stop getting your new Friends posts.")
        }
        .sheet(isPresented: $editingCloseFriends) { CloseFriendsView(model: model) { editingCloseFriends = false } }
        .sheet(isPresented: $showingSettings, onDismiss: { Task { await load() } }) {
            SocialSettingsView(model: model, onEditCover: model.backgroundStore == nil ? nil : {
                showingSettings = false
                editingBackground = true
            }) { showingSettings = false }
        }
        .task(id: model.profileRevision) { if model.profileRevision > 0 { await load() } }
        .sheet(isPresented: $reporting) { ReportSheet(model: model, username: username, post: nil, comment: nil, backgroundKey: profile?.backgroundKey) { reporting = false } }
        .confirmationDialog("Block \(Handle.display(username))?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                Task { if let profile, await model.setBlocked(true, profile) { dismiss() } }
            }
        } message: {
            Text("Neither of you will see the other's posts, likes, comments or follows, here or in Messages. They aren't told.")
        }
    }

    private var profileTabs: some View {
        let theme = Theme.current
        return ScrollView(.horizontal) {
            HStack(spacing: Space.s4) {
                ForEach(Tab.allCases.filter { $0 != .saved || isMe }, id: \.self) { option in
                    Button {
                        tab = option
                        if option == .saved { Task { await model.loadSaved() } }
                    } label: {
                        Text(option.rawValue)
                            .font(Typeface.callout)
                            .foregroundStyle(tab == option ? theme.textPrimary.color : theme.textTertiary.color)
                            .frame(minHeight: Metric.headerButton)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityAddTraits(tab == option ? .isSelected : [])
                }
            }
            .padding(.horizontal, Space.s4 + 2)
        }
        .scrollIndicators(.hidden)
        .accessibilityLabel("Profile sections")
    }

    /// Posts in time order, each in its own form. Your own posts carry only their date; a repost or a saved
    /// post shows who wrote it.
    @ViewBuilder
    private func timeline(_ posts: [SocialPost], authors: Bool, onShow: @escaping (SocialPost) -> Void = { _ in }) -> some View {
        if tab == .media {
            PostGrid(model: model, posts: posts, photos: model.photos, layout: .otherProfile, onShow: onShow) { open(.post($0.id)) }
                .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .padding(.horizontal, Space.s4)
        } else {
            LazyVStack(spacing: Space.s5) {
                ForEach(posts) { post in
                    PostTile(model: model, post: post, showsAuthor: authors || post.repostedBy != nil,
                             onAuthor: { if post.author != username { open(.profile(post.author)) } },
                             onOpen: { open(.post(post.id)) })
                        .onAppear { onShow(post) }
                }
            }
            .padding(.horizontal, Space.s4)
        }
    }

    @ViewBuilder
    private func profilePosts(_ profile: SocialProfile) -> some View {
        if profile.isClosed && !isMe {
            EmptyFeed(systemImage: "lock", title: "This account is private",
                      detail: profile.requested ? "You asked to follow \(profile.name). Once they accept, you'll see their posts."
                                                : "Once \(profile.name) accepts your request, you'll see their posts.")
        } else if tab == .saved {
            if !model.savedLoaded && model.saved.isEmpty {
                loading("Loading saved posts…")
            } else if model.saved.isEmpty {
                EmptyFeed(systemImage: "bookmark", title: "Nothing saved yet", detail: "Posts you save appear here. Your saved list is private.")
            } else {
                timeline(model.saved, authors: true)
            }
        } else {
            if let problem {
                ProblemView(systemImage: "exclamationmark.triangle", title: "Posts didn’t load", detail: problem) {
                    Task { await load() }
                }
                .padding(.horizontal, Space.s4)
            }
            if !shownPosts.isEmpty {
                timeline(shownPosts, authors: false) { post in
                    if post.id == shownPosts.last?.id && !pagingFailed { Task { await loadMore() } }
                }
            } else if problem == nil {
                if !hasPosts {
                    loading("Loading \(tab.rawValue.lowercased())…")
                } else if !hasMore {
                    EmptyFeed(systemImage: tab.symbol, title: "No \(tab.rawValue.lowercased()) yet",
                              detail: isMe ? "Your \(tab.rawValue.lowercased()) will appear here." : "\(profile.name)’s \(tab.rawValue.lowercased()) will appear here.")
                }
            }
            if hasMore {
                Group {
                    if loadingMore {
                        ProgressView("Loading older posts…")
                    } else {
                        HeaderPill(pagingFailed ? "Retry loading older posts" : "Load older posts", systemImage: "arrow.down") {
                            Task { await loadMore() }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.s4)
            }
        }
    }

    private func loading(_ title: String) -> some View {
        ProgressView(title)
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.textSecondary.color)
            .tint(Theme.current.textSecondary.color)
            .frame(maxWidth: .infinity)
            .padding(Space.s5)
    }

    private func navigationRow(_ profile: SocialProfile?) -> some View {
        HStack(spacing: Space.s2) {
            if !isTab {
                HeaderButton("Back", systemImage: "chevron.left") { dismiss() }
            }
            Spacer(minLength: 0)
            if let profile {
                if isMe {
                    HeaderButton("Social settings", systemImage: "gearshape") { showingSettings = true }
                } else {
                    HeaderMenu("More", systemImage: "ellipsis") { otherProfileActions(profile) }
                }
            }
        }
        .frame(minHeight: Metric.headerButton)
    }

    private var showsBackground: Bool {
        backgroundImage != nil && loadedBackgroundKey == profile?.backgroundKey
    }

    private var cover: some View {
        GeometryReader { geometry in
            let theme = Theme.current
            ZStack {
                theme.highlightStrong.color
                if showsBackground, let backgroundImage {
                    Image(decorative: backgroundImage, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
            }
        }
        .mask {
            let ink = Theme.current.accent.color
            LinearGradient(stops: [.init(color: ink, location: 0.3), .init(color: ink.opacity(0.55), location: 0.55),
                                   .init(color: ink.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }

    private func loadBackground() async {
        backgroundImage = nil
        loadedBackgroundKey = nil
        backgroundFailed = false
        guard let key = profile?.backgroundKey else { return }
        guard let store = model.backgroundStore else {
            backgroundFailed = true
            return
        }
        do {
            let data = try await store.backgroundPhoto(key)
            let image = await Task.detached { ProfileBackgroundPhoto.decode(data) }.value
            try Task.checkCancellation()
            backgroundImage = image
            loadedBackgroundKey = key
            backgroundFailed = image == nil
        } catch {
            if !Task.isCancelled { backgroundFailed = true }
        }
    }

    @ViewBuilder
    private func otherProfileActions(_ profile: SocialProfile) -> some View {
        if model.privateReason == nil {
            let close = model.closeFriends.contains(username)
            Button(close ? "Remove from close friends" : "Add to close friends", systemImage: close ? "star.slash" : "star") {
                Task {
                    _ = await model.setCloseFriends(close ? model.closeFriends.subtracting([username]) : model.closeFriends.union([username]))
                }
            }
        }
        Button(profile.muted ? "Unmute" : "Mute", systemImage: profile.muted ? "speaker.wave.2" : "speaker.slash") {
            Task { if await model.setMuted(!profile.muted, profile) { await load() } }
        }
        if profile.followsMe {
            Button("Remove follower", systemImage: "person.badge.minus") {
                Task { if await model.removeFollower(username) { await load() } }
            }
        }
        Button("Report", systemImage: "flag") { reporting = true }
        Button("Block", systemImage: "hand.raised", role: .destructive) { confirmingBlock = true }
    }

    private var isMe: Bool { username == model.me }

    /// How tall the cover is before it fades out, and how far it reaches up under the status bar.
    static let coverHeight: CGFloat = Space.s8 * 5
    static let coverOverscroll: CGFloat = Space.s8 * 2

    /// Internal so renders can draw it without the scroll view. The cover sits behind it, set by the scroll.
    @ViewBuilder
    func header(_ profile: SocialProfile) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            avatar(profile)
                .padding(.top, Space.s8 + Space.s7)
            identity(profile)
            profileDetails(profile)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func profileDetails(_ profile: SocialProfile) -> some View {
        let theme = Theme.current
        if let bio = profile.bio, !bio.isEmpty {
            Text(bio).font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        ProfileLinkChips(stored: profile.links)
        profileStats(profile)
        if profile.backgroundKey != nil && backgroundFailed {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s2) { coverError }
                VStack(alignment: .leading, spacing: Space.s2) { coverError }
            }
        } else if profile.backgroundKey != nil && loadedBackgroundKey == nil && model.backgroundStore != nil {
            ProgressView("Loading cover photo…")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .tint(theme.textSecondary.color)
        }
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Space.s2) { profileActions(profile, expands: true) }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s2) { profileActions(profile, expands: false) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: Space.s2) { profileActions(profile, expands: true) }
            }
        }
        if !isMe {
            ArticleSubscribeButton(model: model, handle: profile.username)
        }
    }

    @ViewBuilder
    private var coverError: some View {
        Text("Couldn’t load the cover photo.").font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
        HeaderPill("Retry cover photo") { backgroundRetry += 1 }
    }

    private func profileStats(_ profile: SocialProfile) -> some View {
        // A private account's lists are only for it and its approved followers.
        let canOpen = isMe || !profile.isClosed
        let postCount = model.postCount(profile)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.s4))
        return layout {
            stat(postCount, Self.label(postCount, "post", "posts"))
            stat(profile.followers, Self.label(profile.followers, "follower", "followers"), canOpen: canOpen) {
                open(.people(username, followers: true))
            }
            stat(profile.following, "following", canOpen: canOpen) { open(.people(username, followers: false)) }
        }
    }

    @ViewBuilder private func profileActions(_ profile: SocialProfile, expands: Bool) -> some View {
        if isMe {
            if let edit = model.onEditProfile { HeaderPill("Edit profile", expands: true, action: edit) }
            if let share = model.onShareProfile { HeaderPill("Share", expands: true, action: share) }
            if model.onEditProfile == nil && model.onShareProfile == nil {
                HeaderPill("Settings", systemImage: "gearshape", expands: true) { showingSettings = true }
            }
        } else if profile.iFollow {
            HeaderPill("Following", systemImage: "checkmark", expands: expands) { confirmingUnfollow = true }.disabled(busy)
            messageButton(profile, expands: expands)
        } else if profile.requested {
            HeaderPill("Requested", systemImage: "clock", expands: expands) { Task { await follow(false) } }.disabled(busy)
                .accessibilityHint("Takes back your request")
        } else {
            HeaderPill(profile.privateAccount ? "Request to follow" : profile.followsMe ? "Follow back" : "Follow",
                       isProminent: true, expands: expands) { Task { await follow(true) } }
                .disabled(busy)
            messageButton(profile, expands: expands)
        }
    }

    private func identity(_ profile: SocialProfile) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Text(profile.name).font(Typeface.screenTitle)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Text(Handle.display(profile.username)).font(Typeface.tileRow)
                .foregroundStyle(theme.textSecondary.color)
            if profile.followsMe && !isMe {
                Text(profile.iFollow ? "Friends" : "Follows you").font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    private func avatar(_ profile: SocialProfile) -> some View {
        let theme = Theme.current
        return StoryFace(photo: model.photos[username], name: profile.name, ring: model.ring(for: username),
                  diameter: Space.s8 + Space.s5)
            .onTapGesture { if model.ring(for: username) != nil { model.requestedStories = username } }
            .overlay(alignment: .bottomTrailing) {
                if isMe {
                    Button { model.requestsStoryComposer = true } label: {
                        Image(systemName: "plus")
                            .font(Typeface.tileLabel.weight(.bold))
                            .foregroundStyle(theme.accentOn.color)
                            .frame(width: Metric.choiceMark, height: Metric.choiceMark)
                            .background(theme.accent.color, in: Circle())
                            .overlay {
                                Circle().strokeBorder(theme.surface.color, lineWidth: Metric.selectionOutline)
                            }
                            .frame(width: Metric.headerButton, height: Metric.headerButton, alignment: .bottomTrailing)
                            .offset(x: -Space.s1 / 2, y: -Space.s1 / 2)
                            .contentShape(Circle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Add to your story")
                }
            }
    }

    /// Opens your chat with them in Messages, when their "Who can message me" lets you.
    @ViewBuilder
    private func messageButton(_ profile: SocialProfile, expands: Bool) -> some View {
        if profile.canMessage && model.onMessage != nil || model.contactMaker != nil {
            HStack(spacing: Space.s2) {
                if let onMessage = model.onMessage, profile.canMessage {
                    HeaderPill("Message", systemImage: "bubble.left", expands: expands) { onMessage(profile.username) }
                }
                if let maker = model.contactMaker {
                    AddToContactsButton(maker: maker, username: profile.username, displayName: profile.displayName)
                }
            }
        }
    }

    /// "1 post", "2 posts".
    static func label(_ value: Int, _ one: String, _ many: String) -> String { value == 1 ? one : many }

    private func statLabel(_ value: Int, _ label: String) -> some View {
        let theme = Theme.current
        return (Text(value.formatted()).foregroundStyle(theme.textPrimary.color).fontWeight(.medium)
                + Text(" \(label)").foregroundStyle(theme.textSecondary.color))
            .font(Typeface.caption.monospacedDigit())
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: Metric.headerButton - Space.s2, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(value.formatted()) \(label)")
    }

    /// One stat in the row. One that opens its list is the whole column as a button, which looks the same
    /// and answers a press with SoftPress's scale and fade.
    @ViewBuilder
    private func stat(_ value: Int, _ label: String, canOpen: Bool = false, action: (() -> Void)? = nil) -> some View {
        if canOpen, let action {
            Button(action: action) { statLabel(value, label) }
                .buttonStyle(SoftPress())
                .accessibilityHint("Opens the list")
        } else {
            statLabel(value, label)
        }
    }

    @discardableResult
    private func load(reportProblem: Bool = true) async -> RefreshOutcome {
        do {
            if profile?.backgroundKey != nil && backgroundFailed { backgroundRetry += 1 }
            profile = try await model.profile(username)
            fetched = try await model.posts(by: username)
            postsLoaded = true
            pagingFailed = false
            hasMore = model.hasMore(after: fetched)
            model.remember(fetched)
            problem = nil
            return .done
        } catch SocialError.noSuchPerson(_) {
            // The same response is used for a missing profile and for a block.
            profile = nil
            backgroundImage = nil
            loadedBackgroundKey = nil
            let message = "This profile is unavailable."
            problem = message
            return .failed(message)
        } catch is CancellationError {
            // A newer load replaced this one; it shows the result.
            return .done
        } catch {
            if reportProblem || profile == nil { problem = SocialModel.message(error) }
            return SocialModel.refreshFailure(error)
        }
    }

    /// The next page, once the oldest post shown scrolls into view.
    private func loadMore() async {
        guard hasMore, !loadingMore, let oldest = fetched.last?.feedDate else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await model.posts(by: username, before: oldest)
            guard fetched.last?.feedDate == oldest else { return }
            let shown = Set(fetched.map(\.id))
            fetched += page.filter { !shown.contains($0.id) }
            hasMore = fetched.last?.feedDate != oldest && model.hasMore(after: page)
            pagingFailed = false
            model.remember(page)
        } catch {
            pagingFailed = true
        }
    }

    private func follow(_ on: Bool) async {
        busy = true
        if await model.setFollowing(on, username) { await load() }
        busy = false
    }
}

/// Finding people by handle or name.
struct PeopleSearchView: View {
    let model: SocialModel
    let onPick: (String) -> Void
    /// None when Search is a tab rather than a sheet.
    var onClose: (() -> Void)?
    @State private var query = ""
    @State private var results: [SocialProfile] = []
    /// The query the shown results answer, so "No one matches" never shows while a newer search is still running.
    @State private var answered = ""

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                Text("Search").font(Typeface.screenTitle).foregroundStyle(theme.textPrimary.color)
                Spacer()
                if let onClose { HeaderButton("Close", systemImage: "xmark", action: onClose) }
            }
            SearchBox("People on Totality", text: $query)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if !results.isEmpty {
                        GlassGroup {
                            ForEach(Array(results.enumerated()), id: \.element.username) { index, person in
                                if index > 0 {
                                    Rectangle().fill(theme.textSecondary.color.opacity(Glass.chip)).frame(height: Space.hairline)
                                }
                                Button { onPick(person.username) } label: {
                                    HStack(spacing: Space.s3) {
                                        PersonFace(photo: model.photos[person.username], name: person.name, diameter: Space.s6 + Space.s2)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(person.name).font(Typeface.tileRow.weight(.medium)).foregroundStyle(theme.textPrimary.color)
                                            Text(person.followsMe ? "\(Handle.display(person.username)) · Follows you" : Handle.display(person.username))
                                                .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                        }
                                        Spacer(minLength: Space.s2)
                                        Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textTertiary.color)
                                    }
                                    .frame(minHeight: Metric.headerButton + Space.s2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(SoftPress())
                            }
                        }
                    }
                    if results.isEmpty && !query.isEmpty && answered != query {
                        ProgressView().padding(Space.s4).frame(maxWidth: .infinity).accessibilityLabel("Searching")
                    } else if results.isEmpty && !query.isEmpty {
                        Text("No one matches \"\(query)\".").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    } else if query.isEmpty {
                        Text("Find people by their name or @handle.").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
                .padding(.bottom, Space.s5)
            }
        }
        .padding(Space.s4)
        .background(Backdrop().ignoresSafeArea())
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let asked = query
            results = await model.search(asked)
            answered = asked
        }
    }
}
