import Foundation
import ImageIO
import TotalityCore
import UniformTypeIdentifiers

/// The feeds as they were last shown, sealed with the account's own keys so Social opens at once and offline (GAP-68).
/// It's only ever something to look at: nothing can be done with a post until the server or its room answers.
/// Friends and Close-friends posts are in it, so it is only ever written through the sealed store.
public struct SocialSnapshot: Codable, Equatable, Sendable {
    public static let key = "live.social"
    static let facesKey = "live.social.faces"
    static let kept = 100
    var account: String
    var username: String
    var feed: String
    var forYou: [SavedPost] = []
    var following: [SavedPost] = []
    /// Friends and Close-friends posts, from the encrypted rooms.
    var friends: [SavedPost] = []

    var all: [SavedPost] { forYou + following + friends }
    var ids: Set<UUID> { Set(all.map(\.id)) }
    /// The pictures a thumbnail may be kept for.
    var pictures: Set<String> { Set(all.compactMap { $0.media.first { $0.kind == .photo }?.path }) }
}

struct SavedPost: Codable, Equatable, Sendable {
    var id: UUID
    var author: String
    var authorName: String?
    var audience: Audience
    var title: String?
    var body: String
    var articleSubtitle: String?
    var groupName: String?
    var tags: [String]
    var date: Date
    var edited: Bool
    var likes: Int
    var comments: Int
    var liked: Bool
    var likesHidden: Bool
    var saved: Bool
    var reposts: Int
    var reposted: Bool
    var repostedBy: String?
    var repostedName: String?
    var repostedAt: Date?
    var reason: String?
    var room: String?
    var media: [PostMedia]

    init(_ post: SocialPost) {
        (id, author, authorName, audience, title, body) = (post.id, post.author, post.authorName, post.audience, post.title, post.body)
        (articleSubtitle, groupName, tags, date, edited) = (post.articleSubtitle, post.groupName, post.tags, post.date, post.edited)
        (likes, comments, liked, likesHidden, saved) = (post.likes, post.comments, post.liked, post.likesHidden, post.saved)
        (reposts, reposted, reason, room, media) = (post.reposts, post.reposted, post.reason, post.room, post.media)
        (repostedBy, repostedName, repostedAt) = (post.repostedBy?.handle, post.repostedBy?.name, post.repostedBy?.date)
    }

    var post: SocialPost {
        var post = SocialPost(id: id, author: author, authorName: authorName, audience: audience, title: title, body: body,
                              tags: tags, date: date, edited: edited, likes: likes, comments: comments, liked: liked,
                              reason: reason, room: room, media: media)
        (post.articleSubtitle, post.groupName, post.likesHidden) = (articleSubtitle, groupName, likesHidden)
        (post.saved, post.reposts, post.reposted) = (saved, reposts, reposted)
        if let repostedBy, let repostedAt { post.repostedBy = Reposter(handle: repostedBy, name: repostedName, date: repostedAt) }
        return post
    }
}

extension SocialModel {
    // MARK: Showing

    /// Whether this post is only the saved copy. It can be read and nothing else.
    public func isSavedOnly(_ id: UUID) -> Bool { savedOnly.contains(id) }

    /// Says why, when something was tried on a post that is only a saved copy.
    func lookingOnly(_ id: UUID) -> Bool {
        guard savedOnly.contains(id) else { return false }
        notice = savedRefusal
        return true
    }

    var savedRefusal: String {
        phase == .offline ? SocialError.offline.message : "Social is still opening. Try again in a moment."
    }

    /// New posts wait while the reader has the saved feed in front of them.
    var holdsNewPosts: Bool { savedShowing && readerLooking }

    public func readingFeed() { readerLooking = true }

    /// The person asked for what's new.
    func showNewPosts() { savedShowing = false }

    /// The list on screen, updated where the answer has the same post. What's new waits.
    func held(_ shown: [SocialPost], fresh: [SocialPost], keeping keep: (SocialPost) -> Bool) -> [SocialPost] {
        let found = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return shown.compactMap { post in
            if let new = found[post.id] {
                savedOnly.remove(post.id)
                return new
            }
            return keep(post) ? post : nil
        }
    }

    // MARK: Opening

    /// Opens the saved copy. Every load waits for it, so an older copy never lands on top of a newer read.
    public func restoreSaved() async {
        guard let store = snapshotStore else { return }
        if let restoringSaved { return await restoringSaved.value }
        let turn = savedTurn
        let task = Task { [weak self] in
            let loaded = await store.load(SocialSnapshot.self, key: SocialSnapshot.key)
            let faces = await store.load([String: Data].self, key: SocialSnapshot.facesKey)
            let outbox = await store.load(SocialOutboxFile.self, key: SocialOutboxFile.key)
            guard let self, savedTurn == turn, snapshotStore === store else { return }
            adopt(loaded, faces: faces ?? [:])
            adopt(outbox)
        }
        restoringSaved = task
        await task.value
    }

    func adopt(_ loaded: SocialSnapshot?, faces: [String: Data]) {
        savedIsRead = true
        guard let copy = loaded, copy.account == accountID, me == nil || me == copy.username,
              forYou.isEmpty, following.isEmpty else { return updateSaved() }
        savedCopy = copy
        let friends = copy.friends.map(\.post).filter { mayStillRead($0, as: copy.username) }
        let shown = copy.forYou.map(\.post)
        let followed = copy.following.map(\.post) + friends
        guard !shown.isEmpty || !followed.isEmpty else { return updateSaved() }
        savedOnly = Set((shown + followed).map(\.id))
        savedShowing = true
        savedPrivate.formUnion(Set(friends.filter(\.saved).map(\.id)))
        for (name, face) in faces where photos[name] == nil { photos[name] = face }
        if feed == .forYou, let last = Feed(rawValue: copy.feed) { feed = last }
        // Without this the two lists would be saved half-filled between the two lines.
        savedIsRead = false
        privateFeed = friends
        forYou = shown
        following = followed.sorted { $0.feedDate > $1.feedDate }
        savedIsRead = true
        // What went while the app was closed goes from the file too, not only from here.
        updateSaved()
    }

    /// A Friends post is kept only while this person is still in its room. A room not read yet doesn't say.
    func mayStillRead(_ post: SocialPost, as viewer: String) -> Bool {
        guard let room = post.room, let privatePosts else { return false }
        return privatePosts.rooms.localMembership(in: room, for: viewer) != false
    }

    // MARK: Keeping

    /// Signing out, or another account: the copy and its pictures go, after any save already on its way.
    func eraseSaved() {
        guard let store = snapshotStore else { return }
        let waiting = [savingSaved, keepingThumbnail]
        let pictures = savedCopy?.pictures ?? []
        closeSaved()
        erasingSaved = Task {
            for task in waiting { await task?.value }
            for path in pictures { await store.remove(key: Self.thumbnailKey(path)) }
            await store.remove(key: SocialSnapshot.facesKey)
            await store.remove(key: SocialSnapshot.key)
        }
    }

    /// Signing out: what hasn't been sent goes too. The warning came first.
    public func signedOut() {
        let store = snapshotStore
        let unsent = waiting
        let writing = writingWaiting
        eraseSaved()
        guard let store else { return }
        let earlier = erasingSaved
        erasingSaved = Task {
            await earlier?.value
            _ = await writing?.result
            for item in unsent { for key in item.mediaKeys { await store.remove(key: key) } }
            await store.remove(key: SocialOutboxFile.key)
        }
    }

    /// The content is closing. Nothing more is read or written; the file stays for next time.
    public func closeSaved() {
        savedTurn += 1
        snapshotStore = nil
        restoringSaved = nil
        savedRecheck?.cancel()
        clearWaiting()
        savedCopy = nil
        savedIsRead = false
        savedNeedsSaving = false
        savedShowing = false
    }

    /// Brings the copy in line with what's on screen. A tag's page isn't For You, and Bluesky isn't kept.
    func updateSaved() {
        guard snapshotStore != nil, savedIsRead, let accountID, let username = me ?? savedCopy?.username else { return }
        func keep(_ posts: [SocialPost]) -> [SavedPost] {
            posts.lazy.filter { [blockedAuthors, deletedPostIDs] in
                $0.bluesky == nil && !blockedAuthors.contains($0.author.lowercased()) && !deletedPostIDs.contains($0.id)
            }.prefix(SocialSnapshot.kept).map(SavedPost.init)
        }
        let next = SocialSnapshot(
            account: accountID, username: username, feed: feed.rawValue,
            forYou: tag == nil ? keep(forYou) : keep(savedCopy?.forYou.map(\.post) ?? []),
            following: keep(following.filter { $0.audience == .everyone }),
            friends: keep(following.filter { $0.audience != .everyone })
        )
        guard next != savedCopy, savedCopy != nil || !next.all.isEmpty else { return }
        if let old = savedCopy {
            if !old.ids.isSubset(of: next.ids) { savedLostAccess = true }
            droppedPictures.formUnion(old.pictures.subtracting(next.pictures))
        }
        savedCopy = next
        saveSaved()
    }

    /// One save at a time, always of the latest, so an older copy never lands after a newer one.
    private func saveSaved() {
        guard let store = snapshotStore else { return }
        savedNeedsSaving = true
        guard savingSaved == nil else { return }
        let turn = savedTurn
        savingSaved = Task { [weak self] in
            while let self, savedNeedsSaving, savedTurn == turn, let copy = savedCopy {
                savedNeedsSaving = false
                let losing = savedLostAccess
                savedLostAccess = false
                let dropped = droppedPictures.subtracting(copy.pictures)
                droppedPictures = []
                for path in dropped { await store.remove(key: Self.thumbnailKey(path)) }
                let authors = Set(copy.all.map(\.author) + [copy.username])
                let faces = photos.filter { authors.contains($0.key) }
                do {
                    try await store.save(copy, key: SocialSnapshot.key)
                    try await store.save(faces, key: SocialSnapshot.facesKey)
                } catch {
                    // A locked phone can't be written to. What someone lost access to goes all the same.
                    if losing { await store.remove(key: SocialSnapshot.key) }
                }
            }
            self?.savingSaved = nil
        }
    }

    // MARK: Rechecking

    /// Public posts still only saved are asked for one by one: the server's own rules say whether this person may
    /// still see each. One that's gone leaves the screen and the file; no answer leaves it as it was.
    func recheckSaved() {
        let waiting = Array(Set((forYou + following).filter { $0.audience == .everyone && savedOnly.contains($0.id) }.map(\.id)))
        guard !waiting.isEmpty, savedRecheck == nil else { return }
        let server = server
        let turn = savedTurn
        savedRecheck = Task { [weak self] in
            for start in stride(from: 0, to: waiting.count, by: 6) {
                let answers = await withTaskGroup(of: (UUID, Result<SocialPost?, any Error>).self) { group in
                    for id in waiting[start..<min(start + 6, waiting.count)] {
                        group.addTask {
                            do { return (id, .success(try await server.post(id))) } catch { return (id, .failure(error)) }
                        }
                    }
                    var found: [(UUID, Result<SocialPost?, any Error>)] = []
                    for await answer in group { found.append(answer) }
                    return found
                }
                guard let self, savedTurn == turn, !Task.isCancelled else { return }
                for (id, answer) in answers {
                    guard case .success(let found) = answer, savedOnly.remove(id) != nil else { continue }
                    if let found { checked(found) } else { gone(id) }
                }
            }
            self?.savedRecheck = nil
        }
    }

    // MARK: Thumbnails

    nonisolated static func thumbnailKey(_ path: String) -> String { "social.thumb." + path }

    /// The kept picture of a saved post, when there is one.
    func savedThumbnail(_ item: PostMedia) async -> Data? {
        guard item.kind == .photo, let store = snapshotStore, savedCopy?.pictures.contains(item.path) == true else { return nil }
        return await store.load(Data.self, key: Self.thumbnailKey(item.path))
    }

    /// Whether the saved feed is all there is to go on for this picture.
    func isSavedPicture(_ item: PostMedia) -> Bool {
        !savedOnly.isEmpty && (forYou + following).contains { savedOnly.contains($0.id) && $0.media.contains { $0.path == item.path } }
    }

    /// Keeps a small sealed copy of a feed post's picture. Never a plain one.
    func keepThumbnail(_ data: Data, of item: PostMedia) {
        guard item.kind == .photo, let store = snapshotStore, savedCopy?.pictures.contains(item.path) == true else { return }
        let earlier = keepingThumbnail
        let turn = savedTurn
        keepingThumbnail = Task { [weak self] in
            await earlier?.value
            guard let small = await Self.thumbnail(data), self?.savedTurn == turn,
                  self?.savedCopy?.pictures.contains(item.path) == true else { return }
            try? await store.save(small, key: Self.thumbnailKey(item.path))
            // The post may have gone while it was being written.
            if let self, savedTurn == turn, savedCopy?.pictures.contains(item.path) != true {
                await store.remove(key: Self.thumbnailKey(item.path))
            }
        }
    }

    nonisolated static func thumbnail(_ data: Data) async -> Data? {
        await Task.detached(priority: .utility) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 900]
            let out = NSMutableData()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
            return CGImageDestinationFinalize(dest) ? out as Data : nil
        }.value
    }
}
