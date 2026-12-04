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

/// The public posts you saved, on their own as the Saved tab. Only you see them.
struct SavedPostsView: View {
    let model: SocialModel
    let open: (SocialHomeView.Route) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                ScreenTitle("Saved")
                if !model.savedLoaded && model.saved.isEmpty {
                    LoadingGrid()
                } else if model.saved.isEmpty {
                    EmptyFeed(systemImage: "bookmark", title: "Nothing saved yet", detail: "Tap Save on a public post to keep it here. Only you can see what you saved.")
                        .frame(maxWidth: .infinity)
                } else {
                    PostGrid(model: model, posts: model.saved, photos: model.photos, onShow: { _ in }) { open(.post($0.id)) }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .refreshable { await model.loadSaved() }
        .task { await model.loadSaved() }
    }
}
