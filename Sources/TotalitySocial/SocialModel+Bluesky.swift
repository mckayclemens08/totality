import Foundation
import TotalityCore

/// Bluesky posts in For you, while Totality is small (issue 303, owner's answers 2026-12-06). Reading needs
/// no account and goes from this iPhone straight to Bluesky. Liking, replying, reposting and following go
/// to Bluesky under your own Bluesky account, once you connect it. Nothing of Totality's goes to Bluesky.
extension SocialModel {
    static let showBlueskyKey = "social.bluesky.show"
    /// Totality's switch for everyone, on the website. If it can't be read, the last answer stands.
    static let blueskySwitch = URL(string: "https://app.usetotality.com/config/bluesky.json")!

    /// Whether Bluesky posts show at all: your switch, and Totality's for everyone.
    public var blueskyOn: Bool { showBluesky && blueskyAllowed }

    public func setShowBluesky(_ on: Bool) {
        showBluesky = on
        remembered.set(on, forKey: Self.showBlueskyKey)
        if on { Task { await loadBluesky() } } else { blueskyProblem = nil }
    }

    /// For you with Bluesky mixed in, or Following with your Bluesky follows, when Bluesky is on.
    var mixedForYou: [SocialPost] {
        guard blueskyOn, tag == nil else { return forYou }
        return BlueskyRules.mix(forYou, blueskyPosts.filter { !blueskyHiddenSet.contains($0.bluesky?.did ?? "") })
    }

    var mixedFollowing: [SocialPost] {
        guard blueskyOn, !blueskyFollowing.isEmpty else { return following }
        return (following + blueskyFollowing.filter { !blueskyHiddenSet.contains($0.bluesky?.did ?? "") })
            .sorted { $0.feedDate > $1.feedDate }
    }

    func loadBluesky() async {
        guard showBluesky else { return }
        await checkBlueskySwitch()
        guard blueskyOn else { return }
        do {
            if blueskyHiddenSet.isEmpty { blueskyHiddenSet = Set((try? await server.blueskyHidden()) ?? []) }
            let page = try await blueskyClient.discover(hidden: blueskyHiddenSet)
            blueskyPosts = await withBlueskyViewer(page.posts)
            blueskyProblem = nil
        } catch is CancellationError {
        } catch {
            blueskyProblem = "Bluesky posts can't load right now. Showing Totality posts."
        }
        if let account = blueskyAccount, account.session != nil {
            blueskyFollowing = (try? await withBlueskyViewer(account.timeline())) ?? blueskyFollowing
        }
        await loadBlueskyAvatars(blueskyPosts + blueskyFollowing)
    }

    private func checkBlueskySwitch() async {
        var request = URLRequest(url: Self.blueskySwitch)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadRevalidatingCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let on = json["showBlueskyInForYou"] as? Bool else { return }
        blueskyAllowed = on
        if !on {
            blueskyPosts = []
            blueskyFollowing = []
        }
    }

    /// Marks the posts you already liked or reposted on Bluesky, when you're connected.
    private func withBlueskyViewer(_ posts: [SocialPost]) async -> [SocialPost] {
        guard let account = blueskyAccount, account.session != nil,
              let found = try? await account.viewer(posts.compactMap { $0.bluesky?.uri }) else { return posts }
        return posts.map { post in
            guard let uri = post.bluesky?.uri, let mine = found[uri] else { return post }
            var post = post
            post.liked = mine.like != nil
            post.reposted = mine.repost != nil
            blueskyRecords[uri] = BlueskyRecords(like: mine.like, repost: mine.repost)
            return post
        }
    }

    private func loadBlueskyAvatars(_ posts: [SocialPost]) async {
        for ref in posts.compactMap(\.bluesky) where photos[ref.handle] == nil {
            guard let url = ref.avatar else { continue }
            if let data = try? await blueskyClient.image(url) { photos[ref.handle] = data }
        }
    }

    // MARK: Acting on a Bluesky post

    /// Like, reply and repost go to Bluesky. Without an account connected, the first tap explains where it
    /// would go and offers to connect (mockup screen 4); nothing changes until you do.
    func needsBlueskyAccount(_ post: SocialPost) -> Bool {
        guard post.bluesky != nil else { return false }
        if blueskyAccount?.session == nil {
            blueskyConnectFor = post
            return true
        }
        return false
    }

    func toggleBlueskyLike(_ post: SocialPost, ref: BlueskyRef) async {
        guard !needsBlueskyAccount(post), let account = blueskyAccount else { return }
        let on = !post.liked
        update(post.id) { $0.liked = on; $0.likes += on ? 1 : -1 }
        do {
            if on {
                blueskyRecords[ref.uri, default: .init()].like = try await account.like(ref)
            } else if let record = blueskyRecords[ref.uri]?.like {
                try await account.undo(record)
                blueskyRecords[ref.uri]?.like = nil
            }
        } catch {
            update(post.id) { $0.liked = !on; $0.likes += on ? -1 : 1 }
            blueskyFailure = BlueskyFailure(title: on ? "That like didn't reach Bluesky" : "That didn't reach Bluesky",
                                            detail: Self.blueskyMessage(error))
        }
    }

    func toggleBlueskyRepost(_ post: SocialPost, ref: BlueskyRef) async {
        guard !needsBlueskyAccount(post), let account = blueskyAccount else { return }
        let on = !post.reposted
        update(post.id) { $0.reposted = on; $0.reposts = max(0, $0.reposts + (on ? 1 : -1)) }
        do {
            if on {
                blueskyRecords[ref.uri, default: .init()].repost = try await account.repost(ref)
            } else if let record = blueskyRecords[ref.uri]?.repost {
                try await account.undo(record)
                blueskyRecords[ref.uri]?.repost = nil
            }
        } catch {
            update(post.id) { $0.reposted = !on; $0.reposts = max(0, $0.reposts + (on ? -1 : 1)) }
            blueskyFailure = BlueskyFailure(title: "That repost didn't reach Bluesky", detail: Self.blueskyMessage(error))
        }
    }

    /// A reply you typed under a Bluesky post. It goes to Bluesky as you.
    public func replyOnBluesky(_ text: String, to post: SocialPost) async -> Bool {
        guard let ref = post.bluesky, !needsBlueskyAccount(post), let account = blueskyAccount else { return false }
        do {
            try await account.reply(text, to: ref)
            update(post.id) { $0.comments += 1 }
            return true
        } catch {
            blueskyFailure = BlueskyFailure(title: "That reply didn't reach Bluesky", detail: Self.blueskyMessage(error))
            return false
        }
    }

    public func blueskyReplies(to post: SocialPost) async throws -> [BlueskyReply] {
        guard let ref = post.bluesky else { return [] }
        return try await blueskyClient.replies(to: ref.uri)
    }

    // MARK: Saving, hiding, sending

    func toggleBlueskySaved(_ post: SocialPost, ref: BlueskyRef) async {
        let on = !post.saved
        update(post.id) { $0.saved = on }
        do {
            try await server.setBlueskySaved(on, uri: ref.uri)
            if on {
                if !saved.contains(where: { $0.id == post.id }) { var p = post; p.saved = true; saved.insert(p, at: 0) }
            } else {
                saved.removeAll { $0.id == post.id }
            }
        } catch {
            update(post.id) { $0.saved = !on }
            notice = Self.message(error)
        }
    }

    /// Your saved Bluesky posts, read fresh from Bluesky. One that was deleted or labelled since doesn't come back.
    func savedBluesky() async -> [SocialPost] {
        guard let uris = try? await server.blueskySaves(), !uris.isEmpty,
              let found = try? await blueskyClient.posts(uris) else { return [] }
        let order = Dictionary(uniqueKeysWithValues: uris.enumerated().map { ($1, $0) })
        let posts = await withBlueskyViewer(found).map { var p = $0; p.saved = true; return p }
        await loadBlueskyAvatars(posts)
        return posts.sorted { (order[$0.bluesky?.uri ?? ""] ?? 0) < (order[$1.bluesky?.uri ?? ""] ?? 0) }
    }

    /// Hides someone's Bluesky posts in Totality. It never touches Bluesky.
    public func hideOnBluesky(_ post: SocialPost) async {
        guard let ref = post.bluesky else { return }
        blueskyHiddenSet.insert(ref.did)
        do {
            try await server.setBlueskyHidden(true, did: ref.did)
            notice = "You won't see \(post.displayName) in Totality."
        } catch {
            blueskyHiddenSet.remove(ref.did)
            notice = Self.message(error)
        }
    }

    /// Sends the post's bsky.app link through Messages, end-to-end encrypted like any message.
    func shareBluesky(_ post: SocialPost, ref: BlueskyRef) {
        guard let onShare, let link = ref.webURL else {
            notice = "Sharing to a chat isn't available here."
            return
        }
        onShare(ShareRequest(
            ref: Self.ref(for: post), author: ref.handle, authorName: post.displayName, snippet: String(post.headline.prefix(120)),
            link: link, linkReason: nil, sendsLinkOnly: true
        ))
    }

    // MARK: Account

    public func connectBluesky(signIn: @escaping BlueskyAccount.SignIn) async {
        guard let account = blueskyAccount else { return }
        do {
            try await account.connect(signIn: signIn)
            blueskyConnectFor = nil
            await loadBluesky()
        } catch is CancellationError {
        } catch let error as NSError where error.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && error.code == 1 {
            // The person closed Bluesky's page, which isn't a problem to show.
        } catch {
            blueskyFailure = BlueskyFailure(title: "Bluesky didn't connect", detail: Self.blueskyMessage(error))
        }
    }

    public func disconnectBluesky() {
        blueskyAccount?.disconnect()
        blueskyFollowing = []
        blueskyRecords = [:]
        for post in blueskyPosts { update(post.id) { $0.liked = false; $0.reposted = false } }
    }

    public func blueskyProfile(_ handle: String) async throws -> (BlueskyProfile, [SocialPost])? {
        guard let profile = try await blueskyClient.profile(handle) else { return nil }
        let posts = try await blueskyClient.posts(by: profile.did)
        await loadBlueskyAvatars(posts)
        for post in posts { remember(opened: post) }
        return (profile, posts)
    }

    public func followOnBluesky(_ profile: BlueskyProfile) async -> String? {
        guard let account = blueskyAccount, account.session != nil else { return nil }
        do { return try await account.follow(did: profile.did) } catch {
            blueskyFailure = BlueskyFailure(title: "That follow didn't reach Bluesky", detail: Self.blueskyMessage(error))
            return nil
        }
    }

    public func unfollowOnBluesky(_ record: String) async -> Bool {
        do { try await blueskyAccount?.undo(record); return true } catch {
            blueskyFailure = BlueskyFailure(title: "That didn't reach Bluesky", detail: Self.blueskyMessage(error))
            return false
        }
    }

    public func blueskyFollowRecord(_ profile: BlueskyProfile) async -> String? {
        guard let account = blueskyAccount, account.session != nil else { return nil }
        return try? await account.following(profile.did)
    }

    static func blueskyMessage(_ error: any Error) -> String {
        if let error = error as? BlueskyAccountError { return error.message }
        if let error = error as? SocialError { return error.message }
        return "Bluesky didn't answer. Nothing was changed there. Try again in a moment."
    }
}

/// Your like and repost records on a Bluesky post, which undoing needs.
struct BlueskyRecords: Equatable {
    var like: String?
    var repost: String?
}

/// "That like didn't reach Bluesky" (mockup screen 7).
public struct BlueskyFailure: Identifiable, Equatable {
    public let id = UUID()
    public let title: String
    public let detail: String
}
