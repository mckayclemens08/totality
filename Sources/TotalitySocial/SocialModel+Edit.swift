import Foundation

/// Editing your post's words (GAP-58). The audience and the files never change. A Friends or Close-friends
/// edit goes into the post's encrypted room and nowhere else.
extension SocialModel {
    /// Your own post that has words to change: not an article (it has its own editor), a Bluesky post, one
    /// still waiting to send or a saved copy.
    func canEdit(_ post: SocialPost) -> Bool {
        guard let me, post.author == me, post.bluesky == nil, !post.isArticle,
              !isWaitingPost(post.id), !isSavedOnly(post.id) else { return false }
        return post.audience == .everyone ? keepsPostVersions : post.room != nil && privateReason == nil
    }

    func checkEditing(_ post: SocialPost) async {
        guard !usesHomeSample, !keepsPostVersions, post.audience == .everyone, post.author == me, post.bluesky == nil else { return }
        keepsPostVersions = await server.keepsPostVersions()
    }

    /// False leaves a notice saying why, and the editor keeps what was typed.
    func edit(_ post: SocialPost, title: String, body: String) async -> Bool {
        guard canEdit(post) else {
            notice = "This post can't be edited just now."
            return false
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = PostLimits.problem(title: title, body: body, hasMedia: !post.media.isEmpty) {
            notice = problem
            return false
        }
        let newTitle = title.isEmpty ? nil : title
        if newTitle == post.title, body == post.body { return true }
        let tags = PostTags.find(in: title + " " + body)
        do {
            if post.audience == .everyone {
                try await server.edit(post.id, title: newTitle, body: body, tags: tags)
            } else {
                guard let privatePosts else { throw SocialError.offline }
                try await privatePosts.edit(post, title: newTitle, body: body, tags: tags)
            }
        } catch {
            notice = Self.message(error)
            return false
        }
        update(post.id) {
            $0.title = newTitle
            $0.body = body
            $0.tags = tags
            $0.edited = true
        }
        if post.audience != .everyone { try? await loadFollowing() }
        return true
    }

    /// Earlier words, newest first. A private post's come only from its room. Nil when they couldn't be read.
    func versions(of post: SocialPost) async -> [PostVersion]? {
        if post.audience == .everyone { return try? await server.versions(of: post.id) }
        return privatePosts?.versions(of: post) ?? []
    }
}
