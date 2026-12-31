import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

/// Someone on Bluesky, read-only (mockup screen 8): photo, name, handle, a line saying they're on Bluesky
/// and not Totality, bio, counts, Follow on Bluesky once you've connected, Open, and their recent posts.
struct BlueskyProfileView: View {
    let model: SocialModel
    let handle: String
    let open: (SocialHomeView.Route) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var profile: BlueskyProfile?
    @State private var posts: [SocialPost] = []
    @State private var loadedGeneration: Int?
    @State private var problem: String?
    @State private var loading = true
    @State private var followRecord: String?
    @State private var busy = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack(spacing: Space.s2) {
                    HeaderButton("Back", systemImage: "chevron.left") { dismiss() }
                    Spacer(minLength: 0)
                }
                if let profile, model.blueskyOn, loadedGeneration == model.blueskyGeneration {
                    header(profile)
                    SectionLabel("Recent posts")
                        .padding(.top, Space.s2)
                    if posts.isEmpty {
                        Text("No recent posts to show.").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    }
                    LazyVStack(spacing: Space.s5) {
                        ForEach(posts) { post in
                            PostTile(model: model, post: model.post(post.id) ?? post,
                                     onAuthor: {}, onOpen: { open(.post(post.id)) })
                        }
                    }
                } else if loading {
                    LoadingCard("Social", status: "Loading profile…")
                } else {
                    ProblemView(systemImage: "exclamationmark.triangle", title: "This profile didn't load",
                                detail: problem ?? "Bluesky didn't answer. Try again in a moment.") {
                        Task { await load() }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(Space.s4)
        }
        .topScrollFade()
        .background(Backdrop().ignoresSafeArea())
        .hidesNavigationBar()
        .task { await load() }
    }

    private func header(_ profile: BlueskyProfile) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            PersonFace(photo: model.photos[profile.handle], name: profile.name, diameter: Space.s8 + Space.s5)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(profile.name).font(Typeface.screenTitle).foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(Handle.display(profile.handle)).font(Typeface.tileRow).foregroundStyle(theme.textSecondary.color)
                Label("On Bluesky, not Totality", systemImage: "cloud")
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            if let bio = profile.bio, !bio.isEmpty {
                Text(bio).font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: Space.s4) {
                stat(profile.posts, profile.posts == 1 ? "post" : "posts")
                stat(profile.followers, profile.followers == 1 ? "follower" : "followers")
                stat(profile.following, "following")
            }
            HStack(spacing: Space.s2) {
                if model.blueskyConnected {
                    if let followRecord {
                        HeaderPill("Following on Bluesky", systemImage: "checkmark", expands: true) {
                            Task {
                                busy = true
                                if await model.unfollowOnBluesky(followRecord) { self.followRecord = nil }
                                busy = false
                            }
                        }
                        .disabled(busy)
                    } else {
                        HeaderPill("Follow on Bluesky", isProminent: true, expands: true) {
                            Task {
                                busy = true
                                followRecord = await model.followOnBluesky(profile)
                                busy = false
                            }
                        }
                        .disabled(busy)
                    }
                }
                if let url = profile.webURL {
                    Link(destination: url) {
                        Label("Open", systemImage: "arrow.up.right")
                            .font(Typeface.callout.weight(.medium))
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                            .neumorphic(.raised, in: Capsule())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityHint("Opens their page on Bluesky")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stat(_ value: Int, _ label: String) -> some View {
        let theme = Theme.current
        return HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
            Text(value.formatted(.number.notation(.compactName))).font(Typeface.callout.weight(.semibold))
                .foregroundStyle(theme.textPrimary.color)
            Text(label).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            guard let found = try await model.blueskyProfile(handle) else {
                problem = "This account isn't shown in Totality."
                return
            }
            guard model.isCurrentBluesky(found.generation) else { return }
            loadedGeneration = found.generation
            profile = found.profile
            posts = found.posts
            problem = nil
            followRecord = await model.blueskyFollowRecord(found.profile)
        } catch {
            problem = SocialModel.blueskyMessage(error)
        }
    }
}

/// The first like, reply or repost on a Bluesky post explains where it goes (mockup screen 4).
struct BlueskyConnectSheet: View {
    let model: SocialModel
    let post: SocialPost
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var connecting = false

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            Text("Act on this on Bluesky?").font(Typeface.title).foregroundStyle(theme.textPrimary.color)
                .padding(.top, Space.s5)
            Text("\(post.displayName) posted this on Bluesky. Likes, replies and reposts go to Bluesky, under your own Bluesky account.")
                .font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
            Text("You sign in on Bluesky's own page. Totality never sees your password, and never posts your Totality posts there.")
                .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            VStack(spacing: Space.s2) {
                HeaderPill(connecting ? "Connecting…" : "Connect Bluesky", isProminent: true, expands: true) {
                    Task {
                        connecting = true
                        await model.connectBluesky { page, scheme in
                            try await webAuthenticationSession.authenticate(using: page, callbackURLScheme: scheme,
                                                                            preferredBrowserSession: .ephemeral)
                        }
                        connecting = false
                    }
                }
                .disabled(connecting)
                HeaderPill("Not now", expands: true) { model.blueskyConnectFor = nil }
            }
            .padding(.top, Space.s2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.s4)
        .fitsItsSheet()
        .background(Backdrop().ignoresSafeArea())
        .halfSheet()
    }
}

/// Social settings' Bluesky section (mockup screens 6 and 10): the switch, and the account you act as.
struct BlueskySettingsSection: View {
    let model: SocialModel
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var connecting = false
    @State private var confirmingDisconnect = false

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            Toggle(isOn: Binding(get: { model.showBluesky }, set: { model.setShowBluesky($0) })) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("Posts from Bluesky").font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                    Text("Public posts from Bluesky, mixed in while Totality is small")
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            .tint(theme.accent.color)
            if model.showBluesky, !model.blueskyAllowed {
                Text("Bluesky posts are off for everyone right now.")
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            if let handle = model.blueskyHandle {
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text("Connected as").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        Text(handle).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                    }
                    Spacer(minLength: Space.s2)
                    HeaderPill("Disconnect") { confirmingDisconnect = true }
                }
                Text("Likes, replies and reposts on Bluesky posts go out as \(handle). Totality never posts your Totality posts to Bluesky, and Bluesky users never see them. The sign-in is kept only on this iPhone, never on Totality's server.")
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            } else if model.blueskyAccount?.needsDisconnect == true {
                HeaderPill("Disconnect") { confirmingDisconnect = true }
            } else {
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text("Bluesky account").font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                        Text("Only needed to like, reply or repost").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: Space.s2)
                    HeaderPill(connecting ? "Connecting…" : "Connect Bluesky") {
                        Task {
                            connecting = true
                            await model.connectBluesky { page, scheme in
                                try await webAuthenticationSession.authenticate(using: page, callbackURLScheme: scheme,
                                                                                preferredBrowserSession: .ephemeral)
                            }
                            connecting = false
                        }
                    }
                    .disabled(connecting || !model.showBluesky)
                }
            }
        }
        .confirmationDialog("Disconnect Bluesky?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await model.disconnectBluesky() } }
        } message: {
            Text("This signs this iPhone out of Bluesky. Things you already did on Bluesky stay there.")
        }
    }
}

/// What you saved from Bluesky while its posts are switched off: nothing is fetched, only your own list is
/// read, and each row opens the post on Bluesky.
struct SavedFromBlueskyList: View {
    let links: [URL]

    var body: some View {
        if !links.isEmpty {
            GlassGroup {
                ForEach(links, id: \.self) { link in
                    if link != links.first { Divider() }
                    Link(destination: link) {
                        HStack(spacing: Space.s2) {
                            Text("Saved from Bluesky").font(Typeface.tileRow).foregroundStyle(Theme.current.textPrimary.color)
                            Spacer(minLength: Space.s2)
                            Image(systemName: "arrow.up.right").foregroundStyle(Theme.current.textSecondary.color)
                        }
                        .frame(minHeight: Metric.headerButton)
                        .contentShape(Rectangle())
                    }
                }
            }
        }
    }
}

/// "From Bluesky": where the audience chip goes on a Bluesky post (mockup screens 1-3).
struct FromBlueskyChip: View {
    var onPhoto = false

    var body: some View {
        Group {
            if onPhoto {
                PhotoChip { Text("from Bluesky") }
            } else {
                GlassChip("from Bluesky")
            }
        }
        .fixedSize()
        .accessibilityLabel("From Bluesky, not Totality")
    }
}

/// The ••• menu on a Bluesky post (mockup screen 9): hide them in Totality, open it on Bluesky, and report
/// it to Bluesky's own moderation, which happens on Bluesky's site.
struct BlueskyPostMenuItems: View {
    let model: SocialModel
    let post: SocialPost

    var body: some View {
        if let ref = post.bluesky {
            Button("Hide \(post.displayName) in Totality", systemImage: "eye.slash") {
                Task { await model.hideOnBluesky(post) }
            }
            if let url = ref.webURL {
                Link(destination: url) { Label("Open on Bluesky", systemImage: "arrow.up.right") }
                Link(destination: url) { Label("Report on Bluesky", systemImage: "flag") }
            }
        }
    }
}
