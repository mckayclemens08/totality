import Foundation
import TotalityCore

/// Who may send a post to a chat, and what a copied link is. Pure, so the rules test without a server.
public enum SharePolicy {
    /// Anyone can share a public or Friends post, except one by someone you blocked. Only the author can share a
    /// Close-friends post, since the people it was written for chose who sees it.
    public static func canShare(_ post: SocialPost, me: String?, blocked: Set<String>) -> Bool {
        if blocked.contains(post.author.lowercased()) { return false }
        switch post.audience {
        case .everyone, .friends: return true
        case .closeFriends: return me != nil && post.author.lowercased() == me?.lowercased()
        }
    }

    /// Copy link and the system share sheet work for public posts only: a link to anything else would open nothing.
    public static func link(for post: SocialPost) -> URL? {
        post.audience == .everyone ? URL(string: "https://usetotality.com/post/\(post.id.uuidString.lowercased())") : nil
    }

    /// Accept only the exact public post URL written by Copy Link.
    public static func publicPostID(in url: URL) -> UUID? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == MailDomain.name,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.hasPrefix("/post/") else { return nil }
        return UUID(uuidString: String(parts.percentEncodedPath.dropFirst("/post/".count)))
    }

    public static func linkReason(for post: SocialPost) -> String? {
        post.audience == .everyone ? nil : "Copy link is off: only \(post.audience == .friends ? "friends" : "close friends") can open this post."
    }
}

extension SocialModel {
    /// The post as a ref for another module: its ID, and a title for the sender's own picker. Social's posts
    /// have no sealed key of their own here, so the ref names no key.
    public static func ref(for post: SocialPost) -> ContentRef {
        ContentRef(module: .social, kind: .post, id: post.id, keyRef: .plain, preview: .init(title: String(post.headline.prefix(120))))
    }

    public func canShare(_ post: SocialPost) -> Bool {
        if post.bluesky != nil { return onShare != nil }
        return SharePolicy.canShare(post, me: me, blocked: blockedAuthors)
    }

    /// Opens the share sheet. Nothing is sent until the person picks chats and presses Send.
    public func share(_ post: SocialPost) {
        if let ref = post.bluesky { return shareBluesky(post, ref: ref) }
        guard canShare(post) else {
            notice = post.audience == .closeFriends ? "Only the author can share a Close-friends post." : "You can't share this post."
            return
        }
        guard let onShare else {
            notice = "Sharing to a chat isn't available here."
            return
        }
        onShare(ShareRequest(
            ref: Self.ref(for: post), author: post.author, authorName: post.displayName, snippet: String(post.headline.prefix(120)),
            link: SharePolicy.link(for: post), linkReason: SharePolicy.linkReason(for: post)
        ))
    }

    /// Resolves a link with the recipient’s current access. Saved feed rows and the sender’s preview
    /// cannot establish that access.
    func resolveSharedPost(_ ref: ContentRef, author: String?) async throws -> SocialPost? {
        guard ref.module == .social, ref.kind == .post else { return nil }
        let author = author?.lowercased()
        if let author, blockedAuthors.contains(author) { return nil }
        let revision = sharedAudienceRevision
        let viewer = try await server.me().lowercased()
        let found: SocialPost?
        if let post = try await server.post(ref.id), post.audience == .everyone {
            found = post
        } else if let privatePosts {
            let following = Set(try await everyoneFollowed(by: viewer).map { $0.username.lowercased() })
            found = try await privatePosts.sharedPost(ref.id, author: author, viewer: viewer, following: following) { owner in
                let friends = try await server.friends()
                return friends.contains { $0.lowercased() == owner }
            }
        } else {
            found = nil
        }
        try Task.checkCancellation()
        guard let found, revision == sharedAudienceRevision,
              author == nil || author == found.author.lowercased(),
              !blockedAuthors.contains(found.author.lowercased()) else { return nil }
        return found
    }

    /// The public URL can resolve only the current public row. Private room copies and cached feed
    /// rows cannot authorize opening a public link.
    func resolvePublicPostLink(_ id: UUID) async throws -> SocialPost? {
        let revision = sharedAudienceRevision
        _ = try await server.me()
        let post = try await server.post(id)
        try Task.checkCancellation()
        guard revision == sharedAudienceRevision, let post, post.id == id, post.audience == .everyone,
              !deletedPostIDs.contains(id), !blockedAuthors.contains(post.author.lowercased()) else { return nil }
        return post
    }

    public func sharedCard(_ ref: ContentRef, author: String?) async -> SharedCardState {
        let revision = sharedAudienceRevision
        do {
            guard let found = try await resolveSharedPost(ref, author: author) else { return .unavailable(author: author) }
            var thumbnail: Data?
            if let cover = found.photos.first { thumbnail = try? await mediaData(cover) }
            guard !Task.isCancelled, revision == sharedAudienceRevision else { return .unavailable(author: author) }
            return .card(SharedCardContent(
                authorName: found.displayName, author: found.author, audience: found.audience.name,
                text: String(found.headline.prefix(300)), thumbnail: thumbnail,
                likes: found.likesHidden ? nil : found.likes, comments: found.comments
            ))
        } catch SocialError.signedOut {
            return .unavailable(author: author)
        } catch {
            return .failed
        }
    }

    /// A tap rechecks access before navigating. The detail view uses this same resolver.
    public func openShared(_ ref: ContentRef, author: String?, revision: [UUID] = [],
                           canOpen: @MainActor () -> Bool) async -> SharedCardState? {
        do {
            guard let post = try await resolveSharedPost(ref, author: author), canOpen() else {
                return .unavailable(author: author)
            }
            stageSharedPost(post, ref: ref, author: author, revision: revision)
            return nil
        } catch SocialError.signedOut {
            return .unavailable(author: author)
        } catch {
            return .failed
        }
    }

    /// A task or Listen control supplies a local ref. Use the same access check as a shared card.
    public func openLinkedPost(_ ref: ContentRef, revision: [UUID], canOpen: @MainActor () -> Bool) async -> TaskSourceAvailability {
        let cached = post(ref.id)
        if taskSourceAvailability(ref.id) == .missing { return .missing }
        let author = cached?.author
        do {
            let found = try await resolveSharedPost(ref, author: author)
            guard canOpen() else { return .unavailable }
            guard let found else {
                guard cached?.audience == .everyone else { return .unavailable }
                deletedPostIDs.insert(ref.id)
                return .missing
            }
            stageSharedPost(found, ref: ref, author: author, revision: revision)
            return .available
        } catch {
            return .unavailable
        }
    }

    private func stageSharedPost(_ post: SocialPost, ref: ContentRef, author: String?, revision: [UUID]) {
        stagedSharedPost = (post, revision)
        requestedSharedPost = SharedContentLink.Shared(ref: ref, author: author)
    }
}
