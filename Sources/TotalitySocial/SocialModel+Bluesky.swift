import Foundation
import TotalityCore

/// Bluesky posts in For you, while Totality is small (issue 303, owner's answers 2026-12-06). Reading needs
/// no account and goes from this iPhone straight to Bluesky. Liking, replying, reposting and following go
/// to Bluesky under your own Bluesky account, once you connect it. Nothing of Totality's goes to Bluesky.
extension SocialModel {
    static let showBlueskyKey = "social.bluesky.show"
    /// Totality's switch for everyone, on the website.
    static let blueskySwitch = URL(string: "https://app.usetotality.com/config/bluesky.json")!

    /// Whether Bluesky posts show at all: your switch, and Totality's for everyone.
    public var blueskyOn: Bool { showBluesky && blueskyAllowed }
    var blueskyGeneration: Int { blueskyAvailability.generation }
    static let blueskyOff = SocialError.refused("Bluesky posts are unavailable right now.")

    public func setShowBluesky(_ on: Bool) {
        showBluesky = on
        remembered.set(on, forKey: Self.showBlueskyKey)
        if on {
            savedFromBluesky = []
            Task { await loadBluesky() }
        } else {
            clearBluesky()
        }
    }

    /// For you with Bluesky mixed in, or Following with your Bluesky follows, when Bluesky is on.
    var mixedForYou: [SocialPost] {
        // The saved copy kept these as shown, so they're here from the first frame.
        guard blueskyOn, tag == nil else { return forYou }
        return BlueskyRules.mix(forYou, blueskyPosts.filter { !blueskyHiddenSet.contains($0.bluesky?.did ?? "") })
    }

    var mixedFollowing: [SocialPost] {
        guard blueskyOn, !blueskyFollowing.isEmpty else { return following }
        return (following + blueskyFollowing.filter { !blueskyHiddenSet.contains($0.bluesky?.did ?? "") })
            .sorted { $0.feedDate > $1.feedDate }
    }

    /// The Following and Friends pills. What you've posted that hasn't gone yet sits on top.
    func followingPosts(friendsOnly: Bool) -> [SocialPost] {
        waitingPosts.filter { !friendsOnly || $0.audience != .everyone }
            + (friendsOnly ? following.filter { $0.audience != .everyone } : mixedFollowing)
    }

    func loadBluesky() async {
        guard let turn = await blueskyAccess(recheck: true) else { return }
        do {
            let hidden = try await blueskyIdentifiers(.hidden, turn: turn)
            blueskyHiddenSet.formUnion(hidden)
        } catch is CancellationError {
            return
        } catch {
            // Read-only browsing also works before the device's content key is available.
        }
        do {
            try requireBluesky(turn)
            let page = try await blueskyClient.discover(hidden: blueskyHiddenSet)
            let posts = await withBlueskyViewer(page.posts, turn: turn)
            try requireBluesky(turn)
            if holdsNewPosts {
                noteWaiting(posts, beyond: blueskyPosts)
                blueskyPosts = held(blueskyPosts, fresh: posts) { _ in true }
            } else {
                blueskyPosts = posts
            }
            blueskyProblem = nil
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentBluesky(turn) else { return }
            blueskyProblem = "Bluesky posts can't load right now. Showing Totality posts."
        }
        if let account = blueskyAccount, account.session != nil, isCurrentBluesky(turn),
           let timeline = try? await account.timeline(), isCurrentBluesky(turn) {
            let posts = await withBlueskyViewer(timeline, turn: turn)
            if isCurrentBluesky(turn), account.session != nil {
                if holdsNewPosts {
                    noteWaiting(posts, beyond: blueskyFollowing)
                    blueskyFollowing = held(blueskyFollowing, fresh: posts) { _ in true }
                } else {
                    blueskyFollowing = posts
                }
            }
        }
        await loadBlueskyAvatars(blueskyPosts + blueskyFollowing, turn: turn)
    }

    func blueskyAccess(recheck: Bool = false) async -> Int? {
        guard showBluesky, !Task.isCancelled else { return nil }
        if !recheck, blueskyOn { return blueskyGeneration }
        let turn = blueskyGeneration
        let allowed = await checkBlueskySwitch()
        return allowed && isCurrentBluesky(turn) ? turn : nil
    }

    func isCurrentBluesky(_ turn: Int) -> Bool {
        !Task.isCancelled && blueskyOn && blueskyGeneration == turn
    }

    func requireBluesky(_ turn: Int) throws {
        guard isCurrentBluesky(turn) else { throw CancellationError() }
    }

    private func checkBlueskySwitch() async -> Bool {
        if let blueskySwitchTask { return await blueskySwitchTask.value }
        let turn = blueskyGeneration
        let load = blueskySwitchLoad
        let task = Task { [weak self] in
            var request = URLRequest(url: Self.blueskySwitch)
            request.timeoutInterval = 10
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            let remaining: Duration?
            if let (data, response) = try? await load(request), let response = response as? HTTPURLResponse,
               response.url == Self.blueskySwitch, BlueskyAvailability.isApproval(data, status: response.statusCode) {
                remaining = BlueskyAvailability.remainingLifetime(age: response.value(forHTTPHeaderField: "Age"))
            } else {
                remaining = nil
            }
            guard let self, !Task.isCancelled, self.blueskyGeneration == turn else { return false }
            self.blueskySwitchTask = nil
            guard let remaining else {
                self.clearBluesky()
                return false
            }
            self.blueskyAvailability.approve(at: .now, for: remaining)
            self.scheduleBlueskyRecheck()
            return true
        }
        blueskySwitchTask = task
        return await task.value
    }

    private func scheduleBlueskyRecheck() {
        blueskyExpiryTask?.cancel()
        blueskyRecheckTask?.cancel()
        guard let expiry = blueskyAvailability.expires else { return }
        blueskyExpiryTask = Task { [weak self] in
            try? await ContinuousClock().sleep(until: expiry)
            guard !Task.isCancelled, let self else { return }
            self.clearBluesky()
        }
        let recheck = expiry.advanced(by: .seconds(-15))
        guard recheck > .now else { return }
        blueskyRecheckTask = Task { [weak self] in
            try? await ContinuousClock().sleep(until: recheck)
            guard !Task.isCancelled, let self else { return }
            _ = await self.blueskyAccess(recheck: true)
        }
    }

    func clearBluesky() {
        blueskyAvailability.invalidate()
        blueskySwitchTask?.cancel()
        blueskySwitchTask = nil
        blueskyExpiryTask?.cancel()
        blueskyExpiryTask = nil
        blueskyRecheckTask?.cancel()
        blueskyRecheckTask = nil
        blueskyPosts = []
        blueskyFollowing = []
        blueskyProblem = nil
        blueskyRecords = [:]
        blueskyAccount?.suspend()
        blueskyConnectFor = nil
        discardBlueskyPosts()
        for handle in blueskyPhotoHandles { photos[handle] = nil }
        blueskyPhotoHandles = []
    }

    /// Called when the app closes this account's content, including for a key change.
    public func forgetBlueskyAccount() {
        clearBluesky()
        blueskyAccount = nil
        blueskyHiddenSet = []
        savedFromBluesky = []
    }

    /// Marks the posts you already liked or reposted on Bluesky, when you're connected.
    private func withBlueskyViewer(_ posts: [SocialPost], turn: Int) async -> [SocialPost] {
        guard isCurrentBluesky(turn), let account = blueskyAccount, account.session != nil,
              let found = try? await account.viewer(posts.compactMap { $0.bluesky?.uri }),
              isCurrentBluesky(turn), account.session != nil else { return posts }
        return posts.map { post in
            guard let uri = post.bluesky?.uri, let mine = found[uri] else { return post }
            var post = post
            post.liked = mine.like != nil
            post.reposted = mine.repost != nil
            blueskyRecords[uri] = BlueskyRecords(like: mine.like, repost: mine.repost)
            return post
        }
    }

    private func loadBlueskyAvatars(_ posts: [SocialPost], turn: Int) async {
        for ref in posts.compactMap(\.bluesky) {
            await loadBlueskyAvatar(ref.avatar, handle: ref.handle, turn: turn)
        }
    }

    private func loadBlueskyAvatar(_ url: URL?, handle: String, turn: Int) async {
        guard isCurrentBluesky(turn), photos[handle] == nil, let url,
              let data = try? await blueskyClient.image(url), isCurrentBluesky(turn) else { return }
        photos[handle] = data
        blueskyPhotoHandles.insert(handle)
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
        guard blueskyOn, !needsBlueskyAccount(post), let account = blueskyAccount else { return }
        let turn = blueskyGeneration
        let on = !post.liked
        update(post.id) { $0.liked = on; $0.likes += on ? 1 : -1 }
        do {
            if on {
                let record = try await account.like(ref)
                try requireBluesky(turn)
                blueskyRecords[ref.uri, default: .init()].like = record
            } else if let record = blueskyRecords[ref.uri]?.like {
                try await account.undo(record)
                try requireBluesky(turn)
                blueskyRecords[ref.uri]?.like = nil
            }
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentBluesky(turn) else { return }
            update(post.id) { $0.liked = !on; $0.likes += on ? -1 : 1 }
            blueskyFailure = BlueskyFailure(title: on ? "That like didn't reach Bluesky" : "That didn't reach Bluesky",
                                            detail: Self.blueskyMessage(error))
        }
    }

    func toggleBlueskyRepost(_ post: SocialPost, ref: BlueskyRef) async {
        guard blueskyOn, !needsBlueskyAccount(post), let account = blueskyAccount else { return }
        let turn = blueskyGeneration
        let on = !post.reposted
        update(post.id) { $0.reposted = on; $0.reposts = max(0, $0.reposts + (on ? 1 : -1)) }
        do {
            if on {
                let record = try await account.repost(ref)
                try requireBluesky(turn)
                blueskyRecords[ref.uri, default: .init()].repost = record
            } else if let record = blueskyRecords[ref.uri]?.repost {
                try await account.undo(record)
                try requireBluesky(turn)
                blueskyRecords[ref.uri]?.repost = nil
            }
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentBluesky(turn) else { return }
            update(post.id) { $0.reposted = !on; $0.reposts = max(0, $0.reposts + (on ? -1 : 1)) }
            blueskyFailure = BlueskyFailure(title: "That repost didn't reach Bluesky", detail: Self.blueskyMessage(error))
        }
    }

    /// The selected comment carries its original Bluesky record reference from the composer.
    func replyOnBluesky(_ text: String, to post: SocialPost, parent: SocialComment?) async -> Bool {
        guard blueskyOn, let ref = post.bluesky, !needsBlueskyAccount(post), let account = blueskyAccount else { return false }
        let turn = blueskyGeneration
        do {
            let target: BlueskyPostLink
            if let parent {
                guard let link = parent.blueskyParent else {
                    throw BlueskyAccountError.failed("That reply's Bluesky address is unavailable.")
                }
                target = link
            } else {
                target = ref.postLink
            }
            try await account.reply(text, root: ref.threadRoot, parent: target)
            try requireBluesky(turn)
            update(post.id) { $0.comments += 1 }
            return true
        } catch is CancellationError {
            return false
        } catch {
            if isCurrentBluesky(turn) {
                blueskyFailure = BlueskyFailure(title: "That reply didn't reach Bluesky", detail: Self.blueskyMessage(error))
            }
            return false
        }
    }

    func blueskyComments(on post: SocialPost) async throws -> [SocialComment] {
        guard let ref = post.bluesky, let turn = await blueskyAccess() else { return [] }
        let replies = try await blueskyClient.replies(to: ref.uri)
        for reply in replies {
            await loadBlueskyAvatar(reply.avatar, handle: reply.handle, turn: turn)
        }
        try requireBluesky(turn)
        return replies.map { reply in
            var comment = SocialComment(id: BlueskyAPI.id(for: reply.id), parent: nil, author: reply.handle,
                                        authorName: reply.name, body: reply.body, date: reply.date)
            comment.blueskyParent = reply.link
            return comment
        }
    }

    // MARK: Saving, hiding, sending

    private func activityKey(turn: Int) async throws -> BlueskyActivity {
        guard let me, let blueskyActivity else { throw SocialError.refused("Your content key isn't available on this device.") }
        let key = try await blueskyActivity(me)
        try requireBluesky(turn)
        return key
    }

    private func blueskyIdentifiers(_ list: BlueskyActivity.List, turn: Int) async throws -> [String] {
        let activity = try await activityKey(turn: turn)
        let rows = try await server.blueskyActivity(list, owner: activity.owner)
        try requireBluesky(turn)
        return rows.compactMap { try? activity.open($0, in: list) }
    }

    func toggleBlueskySaved(_ post: SocialPost, ref: BlueskyRef) async {
        guard blueskyOn else { return }
        let turn = blueskyGeneration
        let on = !post.saved
        update(post.id) { $0.saved = on }
        do {
            let activity = try await activityKey(turn: turn)
            if on {
                try await server.addBlueskyActivity(activity.seal(ref.uri, in: .saves), to: .saves, owner: activity.owner)
            } else {
                try await server.removeBlueskyActivity(activity.digest(for: ref.uri, in: .saves), from: .saves, owner: activity.owner)
            }
            try requireBluesky(turn)
            if on {
                if !saved.contains(where: { $0.id == post.id }) { var p = post; p.saved = true; saved.insert(p, at: 0) }
            } else {
                saved.removeAll { $0.id == post.id }
            }
        } catch {
            guard isCurrentBluesky(turn) else { return }
            update(post.id) { $0.saved = !on }
            notice = Self.message(error)
        }
    }

    /// Your saved Bluesky posts, read fresh from Bluesky. One that was deleted or labelled since doesn't come back.
    func savedBluesky(turn: Int) async -> [SocialPost] {
        guard isCurrentBluesky(turn) else { return [] }
        do {
            let uris = try await blueskyIdentifiers(.saves, turn: turn)
            guard !uris.isEmpty else { return [] }
            let order = Dictionary(uris.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
            let found = try await blueskyClient.posts(uris)
            let posts = await withBlueskyViewer(found, turn: turn).map { var p = $0; p.saved = true; return p }
            await loadBlueskyAvatars(posts, turn: turn)
            try requireBluesky(turn)
            return posts.sorted { (order[$0.bluesky?.uri ?? ""] ?? 0) < (order[$1.bluesky?.uri ?? ""] ?? 0) }
        } catch {
            return []
        }
    }

    /// The switch is off, so Bluesky is asked nothing: the list comes from your own sealed rows. A failure
    /// keeps what was there.
    func loadSavedBlueskyLinks() async {
        guard !showBluesky else { return savedFromBluesky = [] }
        guard let me, let blueskyActivity, let activity = try? await blueskyActivity(me),
              let rows = try? await server.blueskyActivity(.saves, owner: activity.owner),
              self.me == me, !showBluesky else { return }
        savedFromBluesky = rows.compactMap { try? activity.open($0, in: .saves) }.compactMap { uri in
            let parts = uri.split(separator: "/")
            guard parts.count == 4, parts[0] == "at:", parts[2] == "app.bsky.feed.post" else { return nil }
            return URL(string: "https://bsky.app/profile/\(parts[1])/post/\(parts[3])")
        }
    }

    /// Hides someone's Bluesky posts in Totality. It never touches Bluesky.
    public func hideOnBluesky(_ post: SocialPost) async {
        guard blueskyOn, let ref = post.bluesky, !blueskyHiddenSet.contains(ref.did) else { return }
        let turn = blueskyGeneration
        do {
            let activity = try await activityKey(turn: turn)
            try await server.addBlueskyActivity(activity.seal(ref.did, in: .hidden), to: .hidden, owner: activity.owner)
            try requireBluesky(turn)
            blueskyHiddenSet.insert(ref.did)
            notice = "You won't see \(post.displayName) in Totality."
        } catch {
            guard isCurrentBluesky(turn) else { return }
            notice = Self.message(error)
        }
    }

    /// Sends who wrote it, the words and its bsky.app link through Messages, end-to-end encrypted like any message.
    func shareBluesky(_ post: SocialPost, ref: BlueskyRef) {
        guard let onShare, let link = ref.webURL else {
            notice = "Sharing to a chat isn't available here."
            return
        }
        onShare(ShareRequest(
            module: .social, kind: .post, title: "\(post.displayName) on Bluesky", summary: String(post.headline.prefix(300)),
            publicLink: link, disclosure: "Anyone can see this post on Bluesky."
        ))
    }

    // MARK: Account

    public func connectBluesky(signIn: @escaping BlueskyAccount.SignIn) async {
        guard let turn = await blueskyAccess(), let account = blueskyAccount else { return }
        do {
            try await account.connect(signIn: signIn)
            try requireBluesky(turn)
            blueskyConnectFor = nil
            await loadBluesky()
        } catch is CancellationError {
        } catch let error as NSError where error.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && error.code == 1 {
            // The person closed Bluesky's page, which isn't a problem to show.
        } catch {
            guard isCurrentBluesky(turn) else { return }
            blueskyFailure = BlueskyFailure(title: "Bluesky didn't connect", detail: Self.blueskyMessage(error))
        }
    }

    public func disconnectBluesky() async {
        guard let account = blueskyAccount else { return }
        resetBlueskyViewer()
        do {
            try await account.disconnect()
        } catch {
            guard blueskyAccount === account else { return }
            blueskyFailure = BlueskyFailure(title: "Bluesky couldn't finish disconnecting", detail: Self.blueskyMessage(error))
        }
    }

    public func blueskyProfile(_ handle: String) async throws -> (profile: BlueskyProfile, posts: [SocialPost], generation: Int)? {
        guard let turn = await blueskyAccess() else { return nil }
        guard let profile = try await blueskyClient.profile(handle) else { return nil }
        try requireBluesky(turn)
        let posts = try await blueskyClient.posts(by: profile.did)
        await loadBlueskyAvatar(profile.avatar, handle: profile.handle, turn: turn)
        await loadBlueskyAvatars(posts, turn: turn)
        try requireBluesky(turn)
        for post in posts { remember(opened: post) }
        return (profile, posts, turn)
    }

    public func followOnBluesky(_ profile: BlueskyProfile) async -> String? {
        guard blueskyOn, let account = blueskyAccount, account.session != nil else { return nil }
        let turn = blueskyGeneration
        do {
            let record = try await account.follow(did: profile.did)
            try requireBluesky(turn)
            return record
        } catch is CancellationError {
            return nil
        } catch {
            if isCurrentBluesky(turn) {
                blueskyFailure = BlueskyFailure(title: "That follow didn't reach Bluesky", detail: Self.blueskyMessage(error))
            }
            return nil
        }
    }

    public func unfollowOnBluesky(_ record: String) async -> Bool {
        guard blueskyOn, let account = blueskyAccount, account.session != nil else { return false }
        let turn = blueskyGeneration
        do {
            try await account.undo(record)
            try requireBluesky(turn)
            return true
        } catch is CancellationError {
            return false
        } catch {
            if isCurrentBluesky(turn) {
                blueskyFailure = BlueskyFailure(title: "That didn't reach Bluesky", detail: Self.blueskyMessage(error))
            }
            return false
        }
    }

    public func blueskyFollowRecord(_ profile: BlueskyProfile) async -> String? {
        guard blueskyOn, let account = blueskyAccount, account.session != nil else { return nil }
        let turn = blueskyGeneration
        let record = try? await account.following(profile.did)
        return isCurrentBluesky(turn) ? record : nil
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
