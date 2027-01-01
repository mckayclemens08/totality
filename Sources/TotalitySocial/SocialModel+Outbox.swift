import Foundation
import TotalityCore

/// A like, comment or post approved with a tap while offline, sealed on this phone until it has gone.
/// Its ID is made before the first try, and `attempted` is written down before anything leaves, so it is
/// never sent twice, even when the app closes partway.
struct WaitingSocial: Codable, Sendable, Identifiable, Equatable {
    enum Kind: String, Codable { case like, comment, post }
    struct File: Codable, Sendable, Equatable {
        var kind: PostMedia.Kind
        var width: Int?
        var height: Int?
        var duration: Double?
        var size: Int
        var contentType: String
    }

    var id = UUID()
    var kind: Kind
    /// Who may see it: the post's own audience, or the one chosen for a new post. Never changed.
    var audience: Audience
    var date = Date()
    var attempted = false
    /// The post liked or commented on, its room and its author.
    var post: UUID?
    var room: String?
    var author: String?
    var title = ""
    var body = ""
    var parent: UUID?
    var on = false
    var files: [File] = []

    var mediaKeys: [String] { files.indices.map { "social.outbox.media.\(id.uuidString).\($0)" } }
    var words: String { kind == .post ? (title.isEmpty ? body : title) : body }
}

/// A post that was cancelled or refused, with its sealed files, kept until it's posted or thrown away.
struct ReturnedPost: Codable, Sendable, Equatable {
    var id: UUID? = UUID()
    var title: String
    var body: String
    var files: [WaitingSocial.File]?
    var keys: [String]?
}

struct SocialOutboxFile: Codable, Sendable, Equatable {
    static let key = "social.outbox"
    var account: String
    var username: String
    var items: [WaitingSocial]
    var comments: [UUID: String]
    var post: ReturnedPost?
    var more: [ReturnedPost]?
}

/// The server or the room says no: not now and not later.
private struct Refused: Error { var reason: String }
/// Nothing can be said yet, as while a room hasn't loaded.
private struct NotYet: Error {}

extension SocialModel {
    var cantSend: Bool { isNetworkDown() || phase == .offline || phase == .failed("You’re offline") }

    /// A saved copy can't be checked yet, so what's done to it waits the same way.
    func mustWait(_ id: UUID) -> Bool { snapshotStore != nil && (cantSend || isSavedOnly(id)) }

    static func isConnectionLoss(_ error: any Error) -> Bool {
        error as? SocialError == .offline || error as? SharedRoomError == .deliveryUnknown
    }

    // MARK: Showing

    /// Whether a post, or your like on it, hasn't gone yet.
    /// A photo's blur code, worked out off the main thread from the bytes before they're sealed.
    static func blur(_ attachment: Attachment) async -> Data? {
        guard attachment.kind == .photo else { return nil }
        let bytes = attachment.data
        return await Task.detached(priority: .userInitiated) { BlurCode.make(data: bytes) }.value
    }

    public func isWaiting(_ id: UUID) -> Bool {
        waiting.contains { ($0.kind == .post && $0.id == id) || ($0.kind == .like && $0.post == id) }
    }

    func isWaitingPost(_ id: UUID) -> Bool { waiting.contains { $0.kind == .post && $0.id == id } }

    func waitingComments(on post: UUID) -> [WaitingSocial] { waiting.filter { $0.kind == .comment && $0.post == post } }

    var waitingPosts: [SocialPost] { waiting.reversed().filter { $0.kind == .post }.compactMap { waitingPost($0.id) } }

    func waitingPost(_ id: UUID) -> SocialPost? {
        guard let item = waiting.first(where: { $0.kind == .post && $0.id == id }), let author = waitingOwner else { return nil }
        let media = zip(item.files, item.mediaKeys).map { file, key in
            PostMedia(kind: file.kind, path: key, size: file.size, width: file.width, height: file.height,
                      duration: file.duration, store: .totality)
        }
        return SocialPost(id: item.id, author: author, audience: item.audience, title: item.title.isEmpty ? nil : item.title,
                          body: item.body, tags: PostTags.find(in: item.title + " " + item.body), date: item.date, media: media)
    }

    /// The likes still waiting stay on screen over whatever was just read.
    func applyWaiting() {
        for item in waiting where item.kind == .like {
            guard let id = item.post else { continue }
            update(id) {
                guard $0.liked != item.on else { return }
                $0.liked = item.on
                $0.likes = max(0, $0.likes + (item.on ? 1 : -1))
            }
        }
    }

    // MARK: Keeping

    func adopt(_ file: SocialOutboxFile?) {
        waitingIsRead = true
        guard let file, file.account == accountID, me == nil || me == file.username else { return }
        waitingOwner = file.username
        waiting = file.items
        returnedComments = file.comments
        returnedPosts = [file.post].compactMap { $0 } + (file.more ?? [])
        for item in waiting where item.kind == .post { Task { await loadWaitingMedia(item) } }
        applyWaiting()
    }

    /// The pictures of a post still to go, so it shows with them.
    private func loadWaitingMedia(_ item: WaitingSocial) async {
        guard let store = snapshotStore else { return }
        for (file, key) in zip(item.files, item.mediaKeys) where file.kind == .photo {
            if let data = await store.load(Data.self, key: key) { rememberWaiting(data, at: key) }
        }
    }

    func clearWaiting() {
        waiting = []
        returnedComments = [:]
        returnedPosts = []
        sendingWaiting = nil
        waitingIsRead = false
        waitingOwner = nil
        writingWaiting = nil
    }

    /// Whether this account has anything waiting, so the app can send it without Social being opened.
    public static func hasWaiting(in store: SavedSnapshotStore, account: String) async -> Bool {
        let file = await store.load(SocialOutboxFile.self, key: SocialOutboxFile.key)
        return file?.account == account && file?.items.isEmpty == false
    }

    /// One write at a time, in order, of the list as it is now.
    func writeWaiting() async throws {
        guard let store = snapshotStore, let accountID, let username = waitingOwner else { throw SocialError.offline }
        let file = SocialOutboxFile(account: accountID, username: username, items: waiting, comments: returnedComments,
                                    post: returnedPosts.first, more: Array(returnedPosts.dropFirst()))
        let earlier = writingWaiting
        let task = Task {
            _ = await earlier?.result
            try await store.save(file, key: SocialOutboxFile.key)
        }
        writingWaiting = task
        try await task.value
    }

    // MARK: Queueing

    /// Adds one, saved before it shows. False when it couldn't be saved, so the words stay where they are.
    private func queue(_ item: WaitingSocial) async -> Bool {
        await restoreSaved()
        guard let username = me ?? savedCopy?.username ?? waitingOwner, snapshotStore != nil else {
            notice = savedRefusal
            return false
        }
        waitingOwner = username
        waiting.append(item)
        do {
            try await writeWaiting()
            return true
        } catch {
            waiting.removeAll { $0.id == item.id }
            notice = "Couldn’t save that to send later."
            return false
        }
    }

    func queueLike(_ post: SocialPost, attempted: Bool) async {
        await restoreSaved()
        let on = !(self.post(post.id)?.liked ?? post.liked)
        // A second tap before it went takes the first one back.
        if let old = waiting.last(where: { $0.kind == .like && $0.post == post.id }), old.id != sendingWaiting {
            waiting.removeAll { $0.id == old.id }
            if !old.attempted {
                update(post.id) { $0.liked = on; $0.likes = max(0, $0.likes + (on ? 1 : -1)) }
                try? await writeWaiting()
                return
            }
        }
        var item = WaitingSocial(kind: .like, audience: post.audience)
        (item.post, item.room, item.author, item.on, item.attempted) = (post.id, post.room, post.author, on, attempted)
        item.body = post.headline
        if await queue(item) { applyWaiting() }
    }

    func queueComment(_ body: String, on post: SocialPost, replyingTo parent: UUID?, id: UUID, attempted: Bool) async -> Bool {
        await restoreSaved()
        // The same words in the same place, still waiting, are one comment.
        if waiting.contains(where: { $0.kind == .comment && $0.post == post.id && $0.parent == parent && $0.body == body }) { return true }
        var item = WaitingSocial(id: id, kind: .comment, audience: post.audience)
        (item.post, item.room, item.author, item.body, item.parent, item.attempted) = (post.id, post.room, post.author, body, parent, attempted)
        return await queue(item)
    }

    func queuePost(_ audience: Audience, title: String, body: String, attachments: [Attachment], id: UUID, attempted: Bool) async -> SocialPost? {
        await restoreSaved()
        if let known = waitingPost(id) { return known }
        guard let store = snapshotStore else { return nil }
        var item = WaitingSocial(id: id, kind: .post, audience: audience)
        (item.title, item.body, item.attempted) = (title, body, attempted)
        item.files = attachments.map {
            WaitingSocial.File(kind: $0.kind, width: $0.width, height: $0.height, duration: $0.duration,
                               size: $0.data.count, contentType: $0.contentType)
        }
        do {
            for (attachment, key) in zip(attachments, item.mediaKeys) {
                try await store.save(attachment.data, key: key)
                if attachment.kind == .photo { rememberWaiting(attachment.data, at: key) }
            }
        } catch {
            for key in item.mediaKeys { await store.remove(key: key) }
            notice = "Couldn’t save that to send later."
            return nil
        }
        guard await queue(item) else {
            for key in item.mediaKeys { await store.remove(key: key) }
            return nil
        }
        return waitingPost(id)
    }

    // MARK: Words handed back

    func takeReturnedComment(_ post: UUID) async -> String? {
        guard let words = returnedComments.removeValue(forKey: post) else { return nil }
        try? await writeWaiting()
        return words
    }

    /// The oldest post handed back, with its files. It stays kept until `dropReturnedPost`.
    func returnedDraft() async -> (id: UUID, title: String, body: String, attachments: [Attachment])? {
        await restoreSaved()
        guard let kept = returnedPosts.first, let id = kept.id else { return nil }
        var attachments: [Attachment] = []
        for (file, key) in zip(kept.files ?? [], kept.keys ?? []) {
            guard let data = await snapshotStore?.load(Data.self, key: key) else { continue }
            attachments.append(Attachment(kind: file.kind, data: data, width: file.width, height: file.height, duration: file.duration))
        }
        return (id, kept.title, kept.body, attachments)
    }

    /// It was posted or thrown away.
    func dropReturnedPost(_ id: UUID) async {
        guard let index = returnedPosts.firstIndex(where: { $0.id == id }) else { return }
        let gone = returnedPosts.remove(at: index)
        try? await writeWaiting()
        for key in gone.keys ?? [] { await snapshotStore?.remove(key: key) }
    }

    /// Takes it off the screen and keeps its words as a draft.
    private func takeBack(_ item: WaitingSocial) async {
        waiting.removeAll { $0.id == item.id }
        switch item.kind {
        case .like:
            if let id = item.post {
                update(id) { $0.liked = !item.on; $0.likes = max(0, $0.likes + (item.on ? -1 : 1)) }
            }
        case .comment:
            if let id = item.post { returnedComments[id] = [returnedComments[id], item.body].compactMap { $0 }.joined(separator: "\n") }
        case .post:
            // Words alone join each other. A post with files stays its own draft.
            if item.files.isEmpty, var last = returnedPosts.last, (last.files ?? []).isEmpty {
                if last.title.isEmpty { last.title = item.title }
                last.body = [last.body, item.body].joined(separator: "\n")
                returnedPosts[returnedPosts.count - 1] = last
            } else {
                returnedPosts.append(ReturnedPost(title: item.title, body: item.body, files: item.files, keys: item.mediaKeys))
            }
        }
        try? await writeWaiting()
    }

    func cancelWaiting(_ id: UUID) async {
        guard id != sendingWaiting, let item = waiting.first(where: { $0.id == id }) else { return }
        await takeBack(item)
    }

    // MARK: Sending

    /// Sends what's waiting, oldest first, one at a time, after asking again whether it's still allowed.
    public func drainWaiting() async {
        await restoreSaved()
        guard !drainingWaiting, !waiting.isEmpty, !isNetworkDown() else { return }
        drainingWaiting = true
        defer { drainingWaiting = false }
        let turn = savedTurn
        // Only ever as the account that approved it.
        guard let who = try? await server.me(), turn == savedTurn, who == waitingOwner else { return }
        var tried: Set<UUID> = []
        while turn == savedTurn, !isNetworkDown(), var item = waiting.first(where: { !tried.contains($0.id) }) {
            // Keep queue order and never send a post while its cancellation is still reversible.
            if item.id == postUndo?.post.id { return }
            tried.insert(item.id)
            sendingWaiting = item.id
            defer { sendingWaiting = nil }
            do {
                try await checkAccess(item)
                guard turn == savedTurn, waiting.contains(where: { $0.id == item.id }) else { continue }
                if item.attempted, try await alreadyWent(item, as: who) {
                    try await finished(item, turn: turn)
                    continue
                }
                item.attempted = true
                if let index = waiting.firstIndex(where: { $0.id == item.id }) { waiting[index] = item }
                // Written down before anything leaves. A phone that can't write it sends nothing.
                try await writeWaiting()
                guard turn == savedTurn else { return }
                try await deliver(item, as: who)
                try await finished(item, turn: turn)
            } catch let error where Self.isConnectionLoss(error) || error as? SocialError == .postDeliveryUnknown || error.isStop {
                return
            } catch {
                let refusal: String? = switch error {
                case let refused as Refused: refused.reason
                case SocialError.refused(let reason): reason
                case SharedRoomError.notAllowed: "That post isn't available any more."
                default: nil
                }
                guard let refusal, turn == savedTurn else { continue }
                await takeBack(item)
                notice = refusal
            }
        }
    }

    private func finished(_ item: WaitingSocial, turn: Int) async throws {
        guard turn == savedTurn else { return }
        waiting.removeAll { $0.id == item.id }
        // If this can't be written, the next try finds it already there.
        try? await writeWaiting()
        for key in item.mediaKeys { await snapshotStore?.remove(key: key) }
        switch item.kind {
        case .like:
            if item.on, item.audience == .everyone, let author = item.author { nudge(author) }
        case .comment:
            if item.audience == .everyone, let author = item.author { nudge(author) }
            if let id = item.post { update(id) { $0.comments += 1 } }
        case .post:
            try? await loadFollowing()
        }
    }

    private func checkAccess(_ item: WaitingSocial) async throws {
        if item.audience.isEncrypted {
            guard let privatePosts, privatePosts.unavailableReason == nil else { throw NotYet() }
            guard item.kind != .post else { return }
            guard let room = item.room else { throw Refused(reason: "That post isn't available any more.") }
            switch try await privatePosts.stillIn(room) {
            case false?: throw Refused(reason: "That post isn't available any more.")
            case nil: throw NotYet()
            default: return
            }
        }
        guard item.kind != .post, let id = item.post else { return }
        guard try await server.post(id) != nil else { throw Refused(reason: "That post isn't available any more.") }
    }

    private func alreadyWent(_ item: WaitingSocial, as who: String) async throws -> Bool {
        // A minute or two between this phone's clock and the server's.
        let since = item.date.addingTimeInterval(-120)
        switch item.kind {
        case .like:
            return false // Setting it again changes nothing.
        case .comment:
            guard let id = item.post else { return false }
            if item.audience.isEncrypted {
                guard let room = item.room, let privatePosts else { return false }
                return try await privatePosts.reached(item.id, room: room)
            }
            return try await server.comments(on: id).contains {
                $0.author == who && $0.body == item.body && $0.parent == item.parent && $0.date >= since
            }
        case .post:
            if item.audience.isEncrypted { return try await privatePosts?.reached(item.id, audience: item.audience) ?? false }
            return try await server.posts(by: who, before: nil).contains {
                $0.author == who && $0.audience == .everyone && ($0.title ?? "") == item.title && $0.body == item.body
                    && $0.media.count == item.files.count && $0.date >= since
            }
        }
    }

    private func deliver(_ item: WaitingSocial, as who: String) async throws {
        switch item.kind {
        case .like:
            guard let id = item.post else { return }
            if item.audience == .everyone {
                try await server.setLiked(item.on, post: id)
            } else if let privatePosts, let room = item.room {
                try await privatePosts.setLiked(item.on, SocialPost(id: id, author: item.author ?? "", audience: item.audience,
                                                                    body: "", date: item.date, room: room))
            }
        case .comment:
            guard let id = item.post else { return }
            if item.audience == .everyone {
                try await server.comment(item.body, on: id, replyingTo: item.parent)
            } else if let privatePosts, let room = item.room {
                let post = SocialPost(id: id, author: item.author ?? "", audience: item.audience, body: "", date: item.date, room: room)
                try await privatePosts.comment(item.body, on: post, replyingTo: item.parent, id: item.id)
            }
        case .post:
            guard let store = snapshotStore else { throw NotYet() }
            var attachments: [Attachment] = []
            for (file, key) in zip(item.files, item.mediaKeys) {
                guard let data = await store.load(Data.self, key: key) else { throw NotYet() }
                attachments.append(Attachment(kind: file.kind, data: data, width: file.width, height: file.height, duration: file.duration))
            }
            try await send(item, attachments: attachments)
        }
    }
}

extension SocialModel: OutboxSource {
    public var outboxItems: [OutboxItem] {
        waiting.map { item in
            let what = switch item.kind {
            case .like: item.on ? "Like" : "Unlike"
            case .comment: "Comment"
            case .post: item.audience.name + " post"
            }
            return OutboxItem(id: item.id.uuidString, module: .social, title: String(item.words.prefix(80)), detail: "Social · " + what,
                              state: .waiting, canCancel: item.id != sendingWaiting, place: item.audience.name,
                              keepsDraft: item.kind != .like)
        }
    }

    public func retryOutbox(_ id: String) async { await drainWaiting() }

    public func cancelOutbox(_ id: String) async {
        guard let id = UUID(uuidString: id) else { return }
        await cancelWaiting(id)
    }

    public func reviewOutbox(_ id: String) -> Bool { false }
}
