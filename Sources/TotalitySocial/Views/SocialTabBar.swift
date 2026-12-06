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

/// A floating glass capsule with the current tab highlighted and compose in the middle.
struct SocialTabBar: View {
    let selected: SocialTab
    let feedTitle: String
    let me: String?
    let onSelect: (SocialTab) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            capsule(showsTitle: true)
            capsule(showsTitle: false)
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s1)
        .frame(maxWidth: .infinity)
    }

    private func capsule(showsTitle: Bool) -> some View {
        HStack(spacing: Space.s1) {
            ForEach(SocialTab.allCases) { tab in
                if tab == .newPost {
                    AddButton(tab.title) { onSelect(tab) }
                } else {
                    TabItem(
                        tab: tab,
                        title: tab == .feed ? feedTitle : tab.title,
                        showsTitle: showsTitle && tab == selected,
                        isSelected: tab == selected
                    ) { onSelect(tab) }
                    .disabled(tab.destination(me: me) == nil)
                }
            }
        }
        .padding(Space.s1)
        .neumorphic(.raised, in: Capsule())
    }
}

private struct TabItem: View {
    let tab: SocialTab
    let title: String
    let showsTitle: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            Group {
                if showsTitle {
                    Text(title)
                        .font(Typeface.tileRow.weight(.medium))
                        .fixedSize()
                        .padding(.horizontal, Space.s3)
                } else {
                    Image(systemName: tab.systemImage)
                        .font(Typeface.headline)
                        .frame(width: Metric.headerButton)
                }
            }
            .foregroundStyle(isSelected ? theme.accentOn.color : theme.textPrimary.color)
            .frame(minHeight: Metric.headerButton)
            .background {
                if isSelected { Capsule().fill(theme.accent.color) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The public posts you saved, on their own as the Saved tab. Only you see them. A timeline like a profile:
/// each post keeps its own form and its author, newest save first (approved redesign, 2026-12-05).
struct SavedPostsView: View {
    let model: SocialModel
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
        let theme = Theme.current
        let shown = model.saved.filter(filter.includes)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                ScreenTitle("Saved")
                HStack(spacing: Space.s4) {
                    ForEach(Filter.allCases, id: \.self) { option in
                        Button { filter = option } label: {
                            Text(option.rawValue)
                                .font(Typeface.callout)
                                .foregroundStyle(filter == option ? theme.textPrimary.color : theme.textTertiary.color)
                                .frame(minHeight: Metric.headerButton)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityAddTraits(filter == option ? .isSelected : [])
                    }
                }
                .padding(.leading, Space.s1)
                if !model.savedLoaded && model.saved.isEmpty {
                    LoadingGrid()
                } else if shown.isEmpty {
                    EmptyFeed(systemImage: "bookmark", title: filter == .all ? "Nothing saved yet" : "No saved \(filter.rawValue.lowercased()) yet",
                              detail: "Tap Save on a post to keep it here. Only you can see what you saved.")
                        .frame(maxWidth: .infinity)
                } else {
                    LazyVStack(spacing: Space.s5) {
                        ForEach(shown) { post in
                            PostTile(model: model, post: post,
                                     onAuthor: { open(.profile(post.author)) }, onOpen: { open(.post(post.id)) })
                        }
                    }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .refreshable { await model.loadSaved() }
        .task { await model.loadSaved() }
    }
}
