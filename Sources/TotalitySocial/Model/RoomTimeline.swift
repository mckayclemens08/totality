import CryptoKit
import Foundation
import TotalityCore

/// What goes into an author's encrypted room, as the body of one room post. The room's sender is the
/// author of each message: a name written inside a body is never trusted.
public enum RoomMessage: Equatable, Sendable {
    /// The room's first post, from its owner: which audience it's for. It's inside the encryption, so the
    /// server can't tell a Friends room from a Close-friends one.
    case timeline(Audience)
    case post(id: UUID, title: String?, body: String, tags: [String], date: Date, media: [PostMedia] = [])
    case article(id: UUID, title: String, subtitle: String, body: String, tags: [String], media: [PostMedia])
    /// A Friends or Close-friends story. Its file, if any, is sealed and on the story shelf, which deletes it
    /// after a day; every device stops showing the story after 24 hours. `.delete` takes one down early.
    case story(id: UUID, kind: SocialStory.Kind, text: String, background: StoryBackground?, media: [PostMedia])
    /// New words for a post. A version from before edits skips this and keeps showing the old words.
    case edit(post: UUID, title: String?, body: String, tags: [String])
    /// Removes a post or a story.
    case delete(post: UUID)
    case like(post: UUID, on: Bool)
    case comment(id: UUID, post: UUID, parent: UUID?, body: String)
    case uncomment(id: UUID)

    private struct Wire: Codable {
        var v = 1
        var type: String
        var audience: String?
        var id: UUID?
        var post: UUID?
        var parent: UUID?
        var title: String?
        var subtitle: String?
        var body: String?
        var tags: [String]?
        var date: Double?
        var on: Bool?
        var kind: String?
        var background: String?
        /// Each item's key rides here, inside the encryption.
        var media: [PostMedia]?
    }

    public var encoded: String { encoded(for: nil) }

    /// A friend who joins later may be able to read new posts but not the original audience marker.
    /// Owner writes repeat the audience inside their encrypted payload without a separate send.
    func encoded(for audience: Audience?) -> String {
        var w: Wire
        switch self {
        case .timeline(let audience): w = Wire(type: "timeline", audience: audience.rawValue)
        case .post(let id, let title, let body, let tags, let date, let media):
            w = Wire(type: "post", id: id, title: title, body: body, tags: tags, date: date.timeIntervalSince1970, media: media.isEmpty ? nil : media)
        case .article(let id, let title, let subtitle, let body, let tags, let media):
            w = Wire(type: "article", id: id, title: title, subtitle: subtitle, body: body, tags: tags, media: media)
        case .story(let id, let kind, let text, let background, let media):
            w = Wire(type: "story", id: id, body: text, kind: kind.rawValue, background: background?.rawValue, media: media.isEmpty ? nil : media)
        case .edit(let post, let title, let body, let tags): w = Wire(type: "edit", post: post, title: title, body: body, tags: tags)
        case .delete(let post): w = Wire(type: "delete", post: post)
        case .like(let post, let on): w = Wire(type: "like", post: post, on: on)
        case .comment(let id, let post, let parent, let body): w = Wire(type: "comment", id: id, post: post, parent: parent, body: body)
        case .uncomment(let id): w = Wire(type: "uncomment", id: id)
        }
        if let audience, audience.isEncrypted { w.audience = audience.rawValue }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: (try? encoder.encode(w)) ?? Data(), as: UTF8.self)
    }

    static func audienceClaim(in text: String) -> Audience? {
        guard text.utf8.count <= 64_000, let w = try? JSONDecoder().decode(Wire.self, from: Data(text.utf8)),
              let audience = w.audience.flatMap(Audience.init(rawValue:)), audience.isEncrypted,
              let message = RoomMessage(text) else { return nil }
        switch message {
        case .timeline, .post, .article, .story, .edit, .delete: return audience
        default: return nil
        }
    }

    /// Nil for anything this version doesn't understand or that breaks the limits, so a hostile member
    /// can't make a device show something the app itself couldn't post.
    public init?(_ text: String) {
        guard text.utf8.count <= 64_000, let w = try? JSONDecoder().decode(Wire.self, from: Data(text.utf8)), w.v == 1 else { return nil }
        switch w.type {
        case "timeline":
            guard let a = w.audience.flatMap(Audience.init(rawValue:)), a.isEncrypted else { return nil }
            self = .timeline(a)
        case "post":
            let media = w.media ?? []
            guard let id = w.id, let body = w.body, let date = w.date,
                  PostLimits.problem(title: w.title ?? "", body: body, hasMedia: !media.isEmpty) == nil,
                  MediaLimits.problem(media, encrypted: true) == nil else { return nil }
            let tags = (w.tags ?? []).filter { $0.range(of: "^[a-z0-9_]{1,30}$", options: .regularExpression) != nil }
            self = .post(id: id, title: (w.title?.isEmpty ?? true) ? nil : w.title, body: body, tags: Array(tags.prefix(PostTags.limit)),
                         date: Date(timeIntervalSince1970: date), media: media)
        case "article":
            guard let id = w.id, let title = w.title, let body = w.body, let subtitle = w.subtitle,
                  !title.isEmpty, title.count <= 150, subtitle.count <= 280,
                  !body.isEmpty, body.utf8.count <= 32_000 else { return nil }
            let media = w.media ?? []
            guard media.count <= 1, media.allSatisfy({ $0.kind == .photo }),
                  MediaLimits.problem(media, encrypted: true) == nil else { return nil }
            let tags = (w.tags ?? []).filter { $0.wholeMatch(of: /[a-z0-9_]{1,30}/) != nil }
            self = .article(id: id, title: title, subtitle: subtitle, body: body, tags: Array(tags.prefix(10)), media: media)
        case "story":
            let media = w.media ?? []
            guard let id = w.id, let kind = w.kind.flatMap(SocialStory.Kind.init(rawValue:)) else { return nil }
            let text = w.body ?? ""
            let background = w.background.flatMap(StoryBackground.init(rawValue:))
            if w.background != nil, background == nil { return nil }
            guard StoryLimits.problem(kind: kind, text: text, media: media, encrypted: true) == nil else { return nil }
            self = .story(id: id, kind: kind, text: text, background: background, media: media)
        case "edit":
            guard let post = w.post, let body = w.body,
                  body.count <= PostLimits.body, (w.title ?? "").count <= PostLimits.title else { return nil }
            let tags = (w.tags ?? []).filter { $0.range(of: "^[a-z0-9_]{1,30}$", options: .regularExpression) != nil }
            self = .edit(post: post, title: (w.title?.isEmpty ?? true) ? nil : w.title, body: body, tags: Array(tags.prefix(PostTags.limit)))
        case "delete":
            guard let post = w.post else { return nil }
            self = .delete(post: post)
        case "like":
            guard let post = w.post, let on = w.on else { return nil }
            self = .like(post: post, on: on)
        case "comment":
            guard let id = w.id, let post = w.post, let body = w.body,
                  !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, body.count <= PostLimits.comment else { return nil }
            self = .comment(id: id, post: post, parent: w.parent, body: body)
        case "uncomment":
            guard let id = w.id else { return nil }
            self = .uncomment(id: id)
        default:
            return nil
        }
    }
}

/// One author's encrypted room, folded from its history on this device.
public struct RoomTimeline: Equatable, Sendable {
    public let room: String
    /// The room's owner, the only one whose posts count.
    public let owner: String?
    public let audience: Audience?
    public let posts: [SocialPost]
    public let comments: [UUID: [SocialComment]]
    /// Maps each Matrix event ID to the post UUID it created or updated, so room alerts resolve the exact post.
    public var postByEventID: [String: UUID] = [:]
    /// The words each edited post had before, newest first.
    public var versions: [UUID: [PostVersion]] = [:]
    /// Posts this device couldn't open, such as ones sent before it joined.
    public let unreadable: Int
    /// The owner's stories still inside their 24 hours, oldest first.
    public var stories: [SocialStory] = []
    /// What others did that's about you: likes and comments on your posts, and replies to your comments.
    public var activity: [SocialActivity] = []

    /// Replays the room's history. Only the owner (power 100 at that point in the history) can set the
    /// audience, post or delete a post; anyone in the room can like and comment. A comment can be removed by
    /// whoever wrote it or by the owner. Each person's last like counts. Posts come back newest first.
    public static func build(room: String, history: SharedRoomHistory, me: String, now: Date = Date()) -> RoomTimeline {
        var stories: [UUID: SocialStory] = [:]
        var storyOrder: [UUID] = []
        var levels: [String: Int] = [:]
        var owner: String?
        let audience = authenticatedAudience(in: history)
        var posts: [UUID: SocialPost] = [:]
        var order: [UUID] = []
        var deleted: Set<UUID> = []
        var likes: [UUID: [String: Bool]] = [:]
        var likedAt: [UUID: [String: Date]] = [:]
        var comments: [UUID: SocialComment] = [:]
        var commentPost: [UUID: UUID] = [:]
        var commentOrder: [UUID] = []
        var postByEventID: [String: UUID] = [:]
        var unreadable = 0
        var versions: [UUID: [PostVersion]] = [:]
        var editedAt: [UUID: Date] = [:]

        for event in history.events {
            switch event {
            case .roles(let new):
                levels = new
                if owner == nil { owner = new.first { $0.value >= SharedRole.owner.rawValue }?.key }
            case .unreadable:
                unreadable += 1
            case .post(let eventID, let sender, let date, let body):
                guard let message = RoomMessage(body) else { continue }
                let isOwner = (levels[sender] ?? 0) >= SharedRole.owner.rawValue && (owner == nil || owner == sender)
                switch message {
                case .timeline:
                    continue
                case .post(let id, let title, let body, let tags, _, let media):
                    guard isOwner, let audience, posts[id] == nil, !deleted.contains(id) else { continue }
                    // The server's time, not the one written in the post, so an author can't backdate.
                    posts[id] = SocialPost(id: id, author: sender, audience: audience, title: title, body: body, tags: tags, date: date, room: room, media: media)
                    postByEventID[eventID] = id
                    order.append(id)
                case .article(let id, let title, let subtitle, let body, let tags, let media):
                    guard isOwner, let audience, !deleted.contains(id), stories[id] == nil else { continue }
                    if var post = posts[id] {
                        guard post.isArticle else { continue }
                        post.title = title
                        post.articleSubtitle = subtitle
                        post.body = body
                        post.tags = tags
                        post.media = media
                        post.edited = true
                        posts[id] = post
                        postByEventID[eventID] = id
                    } else {
                        var post = SocialPost(id: id, author: sender, audience: audience, title: title, body: body,
                                              tags: tags, date: date, room: room, media: media)
                        post.articleSubtitle = subtitle
                        posts[id] = post
                        postByEventID[eventID] = id
                        order.append(id)
                    }
                case .story(let id, let kind, let text, let background, let media):
                    guard isOwner, let audience, stories[id] == nil, posts[id] == nil, !deleted.contains(id) else { continue }
                    // The server's time, so a story can't be made to last longer than its day.
                    stories[id] = SocialStory(id: id, author: sender, audience: audience, kind: kind, text: text, background: background,
                                              media: media, date: date, room: room)
                    storyOrder.append(id)
                case .edit(let id, let title, let body, let tags):
                    // Only the author's words change. Media, date and audience stay as posted.
                    guard isOwner, var post = posts[id], !post.isArticle,
                          PostLimits.problem(title: title ?? "", body: body, hasMedia: !post.media.isEmpty) == nil,
                          title != post.title || body != post.body else { continue }
                    versions[id, default: []].insert(PostVersion(title: post.title, body: post.body, date: editedAt[id] ?? post.date), at: 0)
                    editedAt[id] = date
                    post.title = title
                    post.body = body
                    post.tags = tags
                    post.edited = true
                    posts[id] = post
                case .delete(let id):
                    guard isOwner else { continue }
                    deleted.insert(id)
                    posts[id] = nil
                    stories[id] = nil
                case .like(let post, let on):
                    guard posts[post] != nil else { continue }
                    likes[post, default: [:]][sender] = on
                    likedAt[post, default: [:]][sender] = date
                case .comment(let id, let post, let parent, let body):
                    guard posts[post] != nil, comments[id] == nil else { continue }
                    if let parent { guard commentPost[parent] == post, comments[parent]?.parent == nil else { continue } }
                    comments[id] = SocialComment(id: id, parent: parent, author: sender, body: body, date: date)
                    commentPost[id] = post
                    commentOrder.append(id)
                case .uncomment(let id):
                    guard let c = comments[id], c.author == sender || isOwner else { continue }
                    comments[id] = nil
                    for (other, value) in comments where value.parent == id { comments[other] = nil }
                }
            }
        }

        var byPost: [UUID: [SocialComment]] = [:]
        for id in commentOrder {
            guard let c = comments[id], let post = commentPost[id], posts[post] != nil else { continue }
            byPost[post, default: []].append(c)
        }
        for (post, list) in byPost { byPost[post] = Self.threaded(list) }
        let built: [SocialPost] = order.compactMap { id in
            guard var post = posts[id] else { return nil }
            let marks = likes[id] ?? [:]
            post.likes = marks.values.filter { $0 }.count
            post.liked = marks[me] ?? false
            post.comments = byPost[id]?.count ?? 0
            return post
        }.sorted { $0.date > $1.date }
        var timeline = RoomTimeline(room: room, owner: owner, audience: audience, posts: built, comments: byPost, unreadable: unreadable)
        timeline.postByEventID = postByEventID
        timeline.versions = versions.filter { posts[$0.key] != nil }
        timeline.stories = storyOrder.compactMap { stories[$0] }.filter { $0.isLive(at: now) }.sorted { $0.date < $1.date }
        for post in built {
            let snippet = String((post.title.flatMap { $0.isEmpty ? nil : $0 } ?? post.body).prefix(140))
            if post.author == me {
                for (who, on) in likes[post.id] ?? [:] where on && who != me {
                    guard let when = likedAt[post.id]?[who] else { continue }
                    timeline.activity.append(SocialActivity(kind: .like, id: likeID(post.id, who), username: who, post: post.id, postSnippet: snippet, date: when))
                }
            }
            for comment in byPost[post.id] ?? [] where comment.author != me {
                let answersYou = comment.parent.flatMap { comments[$0] }?.author == me
                guard answersYou || post.author == me else { continue }
                timeline.activity.append(SocialActivity(
                    kind: answersYou ? .reply : .comment, id: comment.id, username: comment.author, post: post.id, postSnippet: snippet,
                    comment: comment.id, snippet: String(comment.body.prefix(140)), date: comment.date
                ))
            }
        }
        timeline.activity.sort { $0.date > $1.date }
        return timeline
    }

    /// The same like always gets the same ID, so it's only ever told once.
    static func likeID(_ post: UUID, _ who: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data("like|\(post.uuidString.lowercased())|\(who.lowercased())".utf8)).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private static func authenticatedAudience(in history: SharedRoomHistory) -> Audience? {
        guard history.isEncrypted else { return nil }
        var levels: [String: Int] = [:]
        var owner: String?
        for event in history.events {
            switch event {
            case .roles(let new):
                levels = new
                if owner == nil { owner = new.first { $0.value >= SharedRole.owner.rawValue }?.key }
            case .post(_, let sender, _, let body):
                guard sender == owner, (levels[sender] ?? 0) >= SharedRole.owner.rawValue else { continue }
                if let audience = RoomMessage.audienceClaim(in: body) { return audience }
            case .unreadable:
                continue
            }
        }
        return nil
    }

    /// Comments oldest first, each reply straight after the comment it answers.
    static func threaded(_ list: [SocialComment]) -> [SocialComment] {
        let tops = list.filter { $0.parent == nil }
        return tops.flatMap { top in [top] + list.filter { $0.parent == top.id } }
    }
}

/// Friends and Close-friends posts, over the encrypted rooms the app hands Social (`SharedRooms` with
/// `SharedRoomMarker.social`). Each author has at most one room per audience and is its owner; the people
/// who may read it are invited as viewers, who can still like and comment.
///
/// What the server sees: two rooms per author named "Totality posts", who's in each, and when each
/// encrypted post was sent. Everyone in a room can also see who else is in it, which for Close friends
/// means the people on your list can see each other.
@MainActor
public final class PrivatePosts {
    let rooms: any SharedRooms
    var onChange: (@MainActor () -> Void)?
    // Membership can catch up after decryption, with exactly the same posts and event IDs.
    private var joinedTimelines: Set<String> = []
    private(set) var timelines: [String: RoomTimeline] = [:] {
        didSet {
            if timelines.keys != oldValue.keys || timelines.contains(where: { room, timeline in
                guard let old = oldValue[room] else { return true }
                return timeline.postByEventID != old.postByEventID || timeline.posts != old.posts
                    || timeline.comments != old.comments
            }) { onChange?() }
        }
    }

    public init(rooms: any SharedRooms) {
        self.rooms = rooms
    }

    public var unavailableReason: String? { rooms.unavailableReason }

    /// Reads every room this person is in, accepting invites from people they follow first. An invite from
    /// anyone else stays unanswered: a stranger can't put posts in your feed.
    public func refresh(following: Set<String>, acceptInvites: Bool = true) async throws -> [RoomTimeline] {
        if acceptInvites { try await acceptFollowedInvites(following: Set(following.map { $0.lowercased() })) }
        guard let me = await rooms.ownUsername else { throw SocialError.signedOut }
        var found: [String: RoomTimeline] = [:]
        for room in try await rooms.rooms() {
            guard let history = try? await rooms.history(of: room) else { continue }
            let timeline = RoomTimeline.build(room: room, history: history, me: me)
            // A room nobody you follow owns, or one with no audience, isn't a timeline: leave it be.
            guard let owner = timeline.owner, timeline.audience != nil, owner == me || following.contains(owner) else { continue }
            found[room] = timeline
        }
        let joined = Set(found.keys.filter { rooms.localMembership(in: $0, for: me) == true })
        if joined != joinedTimelines {
            joinedTimelines = joined
            onChange?()
        }
        timelines = found
        return found.values.sorted { $0.room < $1.room }
    }

    private func acceptFollowedInvites(following: Set<String>, author: String? = nil) async throws {
        for invite in try await rooms.invites() {
            try Task.checkCancellation()
            guard let inviter = invite.inviter?.lowercased(), following.contains(inviter),
                  author == nil || author == inviter else { continue }
            try? await rooms.accept(invite.room)
        }
    }

    /// Resolves a shared post from current recipient membership and freshly read history.
    /// A cached timeline supplies room hints only.
    func sharedPost(_ id: UUID, author: String?, viewer: String, following: Set<String>,
                    isFriend: (String) async throws -> Bool) async throws -> SocialPost? {
        if let author, author != viewer, !following.contains(author) { return nil }
        guard rooms.unavailableReason == nil, let me = await rooms.ownUsername, me.lowercased() == viewer else {
            throw SocialError.failed("Friends posts couldn’t be loaded.")
        }
        try await acceptFollowedInvites(following: following, author: author)
        let joined = try await rooms.rooms()
        let knownRoom = timelines.values.first { timeline in timeline.posts.contains { $0.id == id } }?.room
        let candidates = joined.filter { room in
            guard let author, let knownOwner = timelines[room]?.owner else { return true }
            return knownOwner.lowercased() == author
        }
        var failedRead: (any Error)?
        for room in candidates.sorted(by: { left, right in
            if left == knownRoom { return right != knownRoom }
            if right == knownRoom { return false }
            return left < right
        }) {
            try Task.checkCancellation()
            do {
                let history = try await rooms.historyForAccessCheck(of: room)
                guard history.isEncrypted,
                      history.members.contains(where: { $0.username.lowercased() == viewer && !$0.isInvited }) else { continue }
                let timeline = RoomTimeline.build(room: room, history: history, me: me)
                guard let owner = timeline.owner?.lowercased(), owner == viewer || following.contains(owner),
                      author == nil || author == owner else { continue }
                guard let post = timeline.posts.first(where: { $0.id == id }) else { continue }
                if post.audience == .friends, owner != viewer, !(try await isFriend(owner)) { return nil }
                try Task.checkCancellation()
                timelines[room] = timeline
                return post
            } catch SharedRoomError.notAllowed {
                continue
            } catch SharedRoomError.notEncrypted {
                continue
            } catch {
                failedRead = error
            }
        }
        if let failedRead { throw failedRead }
        return nil
    }

    /// The room you own for an audience, made the first time it's needed.
    func ownRoom(_ audience: Audience) async throws -> String {
        guard audience.isEncrypted else { throw SocialError.failed("Public posts don't go in a room.") }
        guard let me = await rooms.ownUsername else { throw SocialError.signedOut }
        if let found = try await ownRooms(audience, me: me).first { return found }
        let room = try await rooms.create(inviting: [:])
        try await rooms.post(RoomMessage.timeline(audience).encoded, to: room)
        timelines[room] = RoomTimeline(room: room, owner: me, audience: audience, posts: [], comments: [:], unreadable: 0)
        return room
    }

    /// Your rooms for an audience, the one with the most people first. Usually there's one, but a room made
    /// before Messages had synced the old one can sit beside it, and the fuller one is the list you chose.
    /// When none is known yet, the rooms are read again first, so a new room isn't made beside one that
    /// simply hadn't loaded.
    private func ownRooms(_ audience: Audience, me: String) async throws -> [String] {
        func mine() -> [RoomTimeline] { timelines.values.filter { $0.owner == me && $0.audience == audience } }
        if mine().isEmpty {
            for room in try await rooms.rooms() where timelines[room] == nil {
                guard let history = try? await rooms.history(of: room) else { continue }
                let timeline = RoomTimeline.build(room: room, history: history, me: me)
                if timeline.owner == me, timeline.audience != nil { timelines[room] = timeline }
            }
        }
        let found = mine()
        if found.count < 2 { return found.map(\.room) }
        var counted: [(room: String, people: Int)] = []
        for timeline in found {
            counted.append((timeline.room, (try? await rooms.history(of: timeline.room).members.count) ?? 0))
        }
        return counted.sorted { $0.people != $1.people ? $0.people > $1.people : $0.room < $1.room }.map(\.room)
    }

    /// Who's in your room for an audience, invited or joined, apart from you. Nil when your room for it
    /// can't be found right now, which isn't the same as an empty list.
    public func members(_ audience: Audience) async throws -> Set<String>? {
        guard let me = await rooms.ownUsername else { throw SocialError.signedOut }
        guard let room = try await ownRooms(audience, me: me).first else { return nil }
        return Set(try await rooms.history(of: room).members.map(\.username)).subtracting([me])
    }

    /// Makes your room's members exactly these people. For Friends that's your mutual follows; for Close
    /// friends, your list. Someone removed keeps what they already saw, and gets nothing new.
    public func setMembers(_ people: Set<String>, of audience: Audience) async throws {
        let room = try await ownRoom(audience)
        let current = try await members(audience) ?? []
        for person in people.subtracting(current).sorted() { try await rooms.invite(person, as: .viewer, to: room) }
        for person in current.subtracting(people).sorted() { try await rooms.remove(person, from: room) }
    }

    public func publish(_ audience: Audience, title: String?, body: String, tags: [String], media: [PostMedia] = [], date: Date = Date()) async throws -> UUID {
        try await publishWithRoom(audience, title: title, body: body, tags: tags, media: media, date: date).id
    }

    func publishWithRoom(_ audience: Audience, title: String?, body: String, tags: [String], media: [PostMedia],
                         date: Date, submissionID: UUID? = nil) async throws -> (id: UUID, room: String) {
        let room = try await ownRoom(audience)
        let id = submissionID ?? UUID()
        let message = RoomMessage.post(id: id, title: title, body: body, tags: tags, date: date, media: media).encoded(for: audience)
        do {
            try await rooms.post(message, to: room)
        } catch SharedRoomError.deliveryUnknown {
            guard !Task.isCancelled, let me = timelines[room]?.owner,
                  let history = try? await rooms.history(of: room), history.isEncrypted
            else { throw SharedRoomError.deliveryUnknown }
            let confirmed = history.events.contains {
                guard case .post(let eventID, let sender, _, let body) = $0 else { return false }
                // Matrix event IDs begin with $, unlike a local echo’s transaction ID.
                guard eventID.hasPrefix("$"), sender == me,
                      case .post(let postedID, _, _, _, _, _) = RoomMessage(body) else { return false }
                return postedID == id
            }
            guard confirmed else { throw SharedRoomError.deliveryUnknown }
        }
        return (id, room)
    }

    /// A story into your room for the audience. Its file is already sealed, with its key in `media`.
    func publishArticle(_ audience: Audience, title: String, subtitle: String, body: String,
                        tags: [String], media: [PostMedia], replacing: UUID?) async throws -> UUID {
        let room = try await ownRoom(audience)
        let id = replacing ?? UUID()
        let message = RoomMessage.article(id: id, title: title, subtitle: subtitle, body: body, tags: tags, media: media)
        try await rooms.post(message.encoded(for: audience), to: room)
        return id
    }

    func unpublishArticle(_ id: UUID, audience: Audience) async throws {
        let room = try await ownRoom(audience)
        try await rooms.post(RoomMessage.delete(post: id).encoded(for: audience), to: room)
    }

    public func publishStory(_ audience: Audience, kind: SocialStory.Kind, text: String, background: StoryBackground?,
                             media: [PostMedia]) async throws -> UUID {
        let room = try await ownRoom(audience)
        let id = UUID()
        try await rooms.post(RoomMessage.story(id: id, kind: kind, text: text, background: background, media: media).encoded(for: audience), to: room)
        return id
    }

    public func deleteStory(_ story: SocialStory) async throws {
        guard let room = story.room else { return }
        try await rooms.post(RoomMessage.delete(post: story.id).encoded(for: story.audience), to: room)
    }

    /// New words go to the room the post is already in, and nowhere else.
    func edit(_ post: SocialPost, title: String?, body: String, tags: [String]) async throws {
        guard let room = post.room else { throw SocialError.offline }
        try await rooms.post(RoomMessage.edit(post: post.id, title: title, body: body, tags: tags).encoded(for: post.audience), to: room)
    }

    func versions(of post: SocialPost) -> [PostVersion] {
        post.room.flatMap { timelines[$0]?.versions[post.id] } ?? []
    }

    public func delete(_ post: SocialPost) async throws {
        guard let room = post.room else { return }
        try await rooms.post(RoomMessage.delete(post: post.id).encoded(for: post.audience), to: room)
    }

    public func setLiked(_ liked: Bool, _ post: SocialPost) async throws {
        guard let room = post.room else { return }
        try await rooms.post(RoomMessage.like(post: post.id, on: liked).encoded, to: room)
    }

    public func comment(_ body: String, on post: SocialPost, replyingTo parent: UUID?, id: UUID = UUID()) async throws {
        guard let room = post.room else { return }
        try await rooms.post(RoomMessage.comment(id: id, post: post.id, parent: parent, body: body).encoded, to: room)
    }

    func deleteComment(_ id: UUID, on post: SocialPost) async throws {
        guard let room = post.room else { throw SocialError.offline }
        try await rooms.post(RoomMessage.uncomment(id: id).encoded, to: room)
    }

    /// Whether this person may still see the room, asked of the transport. Nil when it isn't known yet.
    func stillIn(_ room: String) async throws -> Bool? {
        guard let me = await rooms.ownUsername else { return nil }
        if rooms.localMembership(in: room, for: me) == false { return false }
        guard try await rooms.historyForAccessCheck(of: room).isEncrypted else { return false }
        return rooms.localMembership(in: room, for: me)
    }

    /// Whether your post or comment with this ID has already reached the room.
    func reached(_ id: UUID, room: String) async throws -> Bool {
        guard let me = await rooms.ownUsername else { return false }
        return try await rooms.history(of: room).events.contains {
            // Matrix event IDs begin with $, unlike a local echo's transaction ID.
            guard case .post(let eventID, let sender, _, let body) = $0, eventID.hasPrefix("$"), sender == me else { return false }
            switch RoomMessage(body) {
            case .post(let found, _, _, _, _, _), .comment(let found, _, _, _): return found == id
            default: return false
            }
        }
    }

    /// The same, for a post whose room isn't written down: any of your rooms for that audience.
    func reached(_ id: UUID, audience: Audience) async throws -> Bool {
        guard let me = await rooms.ownUsername else { return false }
        for room in try await ownRooms(audience, me: me) where try await reached(id, room: room) { return true }
        return false
    }

    public func comments(on post: SocialPost) -> [SocialComment] {
        guard let room = post.room else { return [] }
        return timelines[room]?.comments[post.id] ?? []
    }
}
