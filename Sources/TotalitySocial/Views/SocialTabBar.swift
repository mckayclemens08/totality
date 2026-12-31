import SwiftUI
import TotalityUI

/// The tabs along the bottom of Social (the canvas the owner approved on 2026-11-19, recommended layout):
/// Feed, Search, the accent + for a new post in the centre, Saved and Profile. The bar shows on the four
/// tab screens, hides on pushed ones (a post, someone else's profile) and stays put while scrolling.
enum SocialTab: CaseIterable, Identifiable, Hashable {
    case feed, search, newPost, saved, profile

    var id: Self { self }

    var title: String {
        switch self {
        case .feed: "Feed"
        case .search: "Search"
        case .newPost: "New post"
        case .saved: "Saved"
        case .profile: "Profile"
        }
    }

    var systemImage: String {
        switch self {
        case .feed: "house"
        case .search: "magnifyingglass"
        case .newPost: "plus"
        case .saved: "bookmark"
        case .profile: "person"
        }
    }

    /// What tapping a tab does: the + opens the composer over the current tab, and every other tab
    /// becomes the one showing. Saved and Profile need you signed in, so they do nothing without a username.
    enum Destination: Equatable {
        case show(SocialTab)
        case compose
    }

    func destination(me: String?) -> Destination? {
        switch self {
        case .newPost: .compose
        case .saved, .profile: me == nil ? nil : .show(self)
        case .feed, .search: .show(self)
        }
    }
}

/// The posts you saved, as a grid. Only you see them.
struct SavedPostsView: View {
    let model: SocialModel
    let onBack: () -> Void
    let open: (SocialHomeView.Route) -> Void
    @State private var filter = Filter.all

    enum Filter: String, CaseIterable {
        case all = "All", media = "Media", articles = "Articles"

        func includes(_ post: SocialPost) -> Bool {
            switch self {
            case .all: true
            case .media: !post.isArticle && (post.video != nil || !post.photos.isEmpty)
            case .articles: post.isArticle
            }
        }
    }

    var body: some View {
        let shown = model.saved.filter(filter.includes)
        ScrollView {
            VStack(spacing: Space.s4) {
                ModuleHeader("Saved", backTitle: "Back", onBack: onBack) {
                    HeaderMenu("More", systemImage: "ellipsis") {
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                }
                if model.phase == .offline {
                    OfflineLine()
                } else {
                    RefreshStatusLine(model.savedRefresher)
                }
                Text("Only you can see these.")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
                if !model.savedLoaded && model.saved.isEmpty {
                    LoadingGrid()
                } else if shown.isEmpty, filter != .all || model.savedFromBluesky.isEmpty {
                    EmptyFeed(systemImage: "bookmark", title: filter == .all ? "Nothing saved yet" : "No saved \(filter.rawValue.lowercased()) yet")
                } else {
                    if !shown.isEmpty { PostSquares(model: model, posts: shown) { open(.post($0.id)) } }
                }
                if filter == .all { SavedFromBlueskyList(links: model.savedFromBluesky) }
            }
            .padding(Space.s4)
        }
        .topScrollFade()
        .background(Backdrop().ignoresSafeArea())
        .pullsToRefresh(with: model.savedRefresher)
        .task { await model.loadSaved() }
    }
}

/// Posts as three squares across: the picture, or the start of the words.
struct PostSquares: View {
    let model: SocialModel
    let posts: [SocialPost]
    let open: (SocialPost) -> Void

    var body: some View {
        let theme = Theme.current
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s1), count: 3), spacing: Space.s1) {
            ForEach(posts) { post in
                Button { open(post) } label: {
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            if post.media.isEmpty {
                                Text(post.headline).font(Typeface.caption).foregroundStyle(theme.textPrimary.color)
                                    .padding(Space.s2)
                            } else {
                                GridCover(model: model, post: post)
                            }
                        }
                        .background(theme.highlight.color)
                        .overlay(alignment: .bottomLeading) {
                            if post.bluesky != nil {
                                PhotoChip { Text("Bluesky") }.padding(Space.s1)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel("\(Handle.display(post.author))\(post.bluesky == nil ? "" : ", from Bluesky"): \(post.headline)")
            }
        }
    }
}

/// One #tag's posts on their own page.
struct TagPostsView: View {
    let model: SocialModel
    let name: String
    let onBack: () -> Void
    let open: (SocialHomeView.Route) -> Void
    @State private var posts: [SocialPost]?
    @State private var failure: String?
    @State private var count: Int?

    var body: some View {
        ScrollView {
            VStack(spacing: Space.s4) {
                ModuleHeader("#" + name, backTitle: "Back", onBack: onBack)
                if let count {
                    Text(count == 1 ? "1 post in the last 30 days" : "\(count.formatted()) posts in the last 30 days")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .padding(.top, -Space.s3)
                }
                if let posts, !posts.isEmpty {
                    PostSquares(model: model, posts: posts) { open(.post($0.id)) }
                } else if posts != nil {
                    EmptyFeed(systemImage: "number", title: "No posts yet")
                } else if let failure {
                    ProblemView(systemImage: "exclamationmark.triangle", title: "Couldn't load", detail: failure) { Task { await load() } }
                } else {
                    LoadingGrid()
                }
            }
            .padding(Space.s4)
        }
        .topScrollFade()
        .background(Backdrop().ignoresSafeArea())
        .hidesNavigationBar()
        .task { await load() }
        .task { count = await model.tagCount(name) }
    }

    private func load() async {
        do {
            posts = try await model.tagPosts(name)
        } catch {
            // Offline shows what's already here with that tag.
            let kept = model.loadedPosts(tagged: name)
            if kept.isEmpty { failure = SocialModel.message(error) } else { posts = kept }
        }
    }
}
