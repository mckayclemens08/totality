import Foundation
import TotalityCore

struct ViewedPostPhoto {
    let data: Data
    let allowsCopy: Bool
}

extension SocialPost {
    func allowsPhotoCopy(_ item: PostMedia, publicAccount: Bool?) -> Bool {
        publicAccount == true && audience == .everyone && video == nil && item.kind == .photo
            && photos.contains(item) && MediaLimits.problem([item], encrypted: false) == nil
    }
}

extension SocialModel {
    func photoCopySourceIsCurrent(_ post: SocialPost) -> Bool {
        me != nil && !deletedPostIDs.contains(post.id) && !deletingPostIDs.contains(post.id)
            && !blockedAuthors.contains(post.author.lowercased())
    }

    /// The public row can also be readable to an approved follower. Only the author's live profile
    /// can confirm that its account is public.
    func photoCopyAvailable(_ item: PostMedia, from post: SocialPost) async -> Bool {
        do { try await requirePublicPhotoCopySource(item, from: post) }
        catch { return false }
        if photoCopyStates[post.id]?[item.path] == .unavailable {
            photoCopyStates[post.id]?[item.path] = nil
        }
        return true
    }

    private func requirePublicPhotoCopySource(_ item: PostMedia, from post: SocialPost) async throws {
        guard photoCopySourceIsCurrent(post), post.allowsPhotoCopy(item, publicAccount: true) else {
            throw PhotoCopyError.unavailable
        }
        let revision = sharedAudienceRevision
        do {
            guard let fresh = try await resolvePublicPostLink(post.id),
                  fresh.author.lowercased() == post.author.lowercased(),
                  let profile = try await server.profile(fresh.author),
                  profile.username.lowercased() == fresh.author.lowercased(),
                  fresh.allowsPhotoCopy(item, publicAccount: profile.confirmedPublicAccount),
                  revision == sharedAudienceRevision, photoCopySourceIsCurrent(fresh) else {
                throw PhotoCopyError.unavailable
            }
            try Task.checkCancellation()
        } catch {
            try Task.checkCancellation()
            throw PhotoCopyError.unavailable
        }
    }

    /// The viewer can open any photo the account can still see.
    func photoForViewer(_ item: PostMedia, from post: SocialPost) async throws -> ViewedPostPhoto {
        // A Bluesky post is public and isn't on Totality's server, so there's nothing there to check it against.
        if post.bluesky != nil, item.store == .bluesky {
            guard photoCopySourceIsCurrent(post), post.photos.contains(item) else { throw PhotoCopyError.unavailable }
            return ViewedPostPhoto(data: try await mediaData(item), allowsCopy: false)
        }
        let revision = sharedAudienceRevision
        let fresh = try await resolveSharedPost(Self.ref(for: post), author: post.author)
        guard let fresh, !deletedPostIDs.contains(post.id), fresh.video == nil,
              let media = fresh.photos.first(where: { $0.path == item.path && $0.store != .stories }) else {
            throw PhotoCopyError.unavailable
        }
        let data = try await mediaData(media)
        let allowsCopy = await photoCopyAvailable(media, from: fresh)
        try Task.checkCancellation()
        guard revision == sharedAudienceRevision, !deletedPostIDs.contains(post.id) else { throw PhotoCopyError.unavailable }
        return ViewedPostPhoto(data: data, allowsCopy: allowsCopy)
    }

    func savePhotoCopy(_ item: PostMedia, from post: SocialPost, using saver: any PhotoCopySaver, report: Bool = false) async {
        guard photoCopySourceIsCurrent(post) else { return }
        let state = photoCopyStates[post.id]?[item.path]
        guard state != .saving, state != .saved else { return }
        let revision = sharedAudienceRevision
        let viewer = me
        photoCopyStates[post.id, default: [:]][item.path] = .saving
        let access = PhotoCopyAccess(
            recheck: { try await self.requirePublicPhotoCopySource(item, from: post) },
            isCurrent: {
                viewer == self.me && revision == self.sharedAudienceRevision && self.photoCopySourceIsCurrent(post)
            }
        )
        do {
            try await requirePublicPhotoCopySource(item, from: post)
            let data = try await mediaData(item)
            try await saver.savePhotoCopy(data, from: .post(id: post.id, media: item.path), access: access)
            guard access.isCurrent() else { throw PhotoCopyError.unavailable }
            photoCopyStates[post.id, default: [:]][item.path] = .saved
            if report { notice = "Saved to Totality Photos" }
        } catch PhotoCopyError.unavailable {
            guard viewer == me else { return }
            photoCopyStates[post.id, default: [:]][item.path] = .unavailable
            if report { notice = "This photo is no longer available to save." }
        } catch {
            guard viewer == me else { return }
            photoCopyStates[post.id, default: [:]][item.path] = .failed
            if report { notice = "This photo couldn’t be saved. Try again." }
        }
    }
}
