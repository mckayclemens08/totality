import Foundation
import TotalityCore

/// Social's part of the notifications system (issue 232, issue 149 step 6). The app hands it to
/// `NotificationHub`, so Social imports no other module.
///
/// Public activity (follows, requests, likes, comments, replies) is read from Totality's server, where it
/// already is. Friends and Close-friends posts are read from the encrypted rooms on this phone, so their
/// words never reach the server: the push that woke the phone said nothing, and the alert is written here.
@MainActor
public final class SocialNotifications: NotificationSource {
    public static let follower = NotificationKind(module: .social, key: "follower", name: "New followers", detail: "")
    public static let request = NotificationKind(module: .social, key: "request", name: "Follow requests", detail: "")
    public static let like = NotificationKind(module: .social, key: "like", name: "Likes", detail: "")
    public static let repost = NotificationKind(module: .social, key: "repost", name: "Reposts", detail: "")
    public static let comment = NotificationKind(module: .social, key: "comment", name: "Comments and replies", detail: "")
    public static let closeFriendsPost = NotificationKind(
        module: .social, key: "closeFriendsPost", name: "Close-friends posts", detail: ""
    )
    public static let friendsPost = NotificationKind(
        module: .social, key: "friendsPost", name: "Friends posts", detail: "", startsOn: false
    )

    /// A few minutes back past the last look, in case the phone's clock and the server's disagree. The
    /// hub never alerts the same ID twice.
    static let overlap: TimeInterval = 10 * 60

    public let module = ModuleID.social
    public let kinds = [follower, request, like, repost, comment, closeFriendsPost, friendsPost]

    private let model: SocialModel
    private let owner: String?
    private let log: ActivityLog
    private let activity: (any SocialActivityServer)?
    /// Likes already counted in an alert, so the next one counts only what's new.
    private let countedLikes: SeenAlerts
    private let publicCursor: NotificationCursor
    private let privateCursor: NotificationCursor
    private let wants: @MainActor (NotificationKind) -> Bool
    private let clock: @Sendable () -> Date

    public init(
        model: SocialModel, owner: String? = nil, defaults: UserDefaults = .standard,
        wants: @escaping @MainActor (NotificationKind) -> Bool = { NotificationHub.shared.allows($0) },
        log: ActivityLog = .shared, clock: @escaping @Sendable () -> Date = Date.init
    ) {
        self.model = model
        self.owner = owner
        self.log = log
        model.requestLog = log
        activity = model.server as? any SocialActivityServer
        countedLikes = SeenAlerts(defaults: defaults, key: "notifications.likes" + (owner.map { "." + $0 } ?? ""), most: 5_000)
        publicCursor = NotificationCursor("social.activity", owner: owner, defaults: defaults)
        privateCursor = NotificationCursor("social.private", owner: owner, defaults: defaults)
        self.wants = wants
        self.clock = clock
    }

    public func newNotifications() async -> [AppNotification] {
        var notes: [AppNotification] = []
        if [Self.follower, Self.request, Self.like, Self.repost, Self.comment].contains(where: wants) {
            notes += await publicNotes()
        }
        if [Self.closeFriendsPost, Self.friendsPost, Self.like, Self.comment].contains(where: wants) {
            notes += await privateNotes()
        }
        return notes
    }

    private func publicNotes() async -> [AppNotification] {
        guard let activity else { return [] }
        let now = clock()
        guard let since = publicCursor.date else {
            publicCursor.date = now
            return []
        }
        guard let found = try? await activity.activity(since: since.addingTimeInterval(-Self.overlap)) else { return [] }
        publicCursor.date = max(since, found.map(\.date).max() ?? since, min(now, since.addingTimeInterval(Self.overlap)))
        return Self.groupLikes(Self.uncounted(found, counted: countedLikes))
    }

    /// Each look back overlaps the last one, so likes an alert already counted are left out.
    static func uncounted(_ found: [SocialActivity], counted: SeenAlerts) -> [SocialActivity] {
        let fresh = found.filter { $0.kind != .like || !counted.contains($0.id.uuidString.lowercased()) }
        counted.add(fresh.filter { $0.kind == .like }.map { $0.id.uuidString.lowercased() })
        return fresh
    }

    /// Decision B4: group Social likes by post ("3 new likes on your post"); keep comments, mentions, and other items instant.
    static func groupLikes(_ items: [SocialActivity], encrypted: Bool = false) -> [AppNotification] {
        var likesByPost: [String: [SocialActivity]] = [:]
        var likeOrder: [String] = []
        var instant: [AppNotification] = []
        for item in items {
            if item.kind == .like, let postID = item.post {
                let key = postID.uuidString.lowercased()
                if likesByPost[key] == nil { likeOrder.append(key) }
                likesByPost[key, default: []].append(item)
            } else {
                instant.append(Self.note(item, encrypted: encrypted))
            }
        }
        let grouped = likeOrder.compactMap { key -> AppNotification? in
            guard let group = likesByPost[key], let latest = group.max(by: { $0.date < $1.date }) else { return nil }
            if group.count == 1 { return Self.note(latest, encrypted: encrypted) }
            let target = latest.post.map { NotificationTarget(module: .social, kind: "post", item: $0.uuidString) }
                ?? NotificationTarget(module: .social, kind: "profile", item: latest.username)
            let body = latest.postSnippet.map { "\u{201C}\($0)\u{201D}" } ?? ""
            return AppNotification(
                // Named by its newest like, so two rounds of the same size aren't taken for one.
                id: "social.likes.\(latest.id.uuidString.lowercased())",
                kind: like,
                title: NotificationPolicy.groupedLikesTitle(count: group.count),
                body: body,
                isPrivate: encrypted,
                thread: key,
                target: target,
                actions: [],
                date: latest.date
            )
        }
        return instant + grouped
    }

    /// New Friends and Close-friends posts by others, and what others did on yours, read again from the rooms.
    private func privateNotes() async -> [AppNotification] {
        let now = clock()
        guard let since = privateCursor.date else {
            privateCursor.date = now
            return []
        }
        await model.load()
        guard let me = model.me else { return [] }
        // Overlaps the last look, since a room may bring its newest first. The hub tells each one only once.
        let recent = since.addingTimeInterval(-Self.overlap)
        let fresh = model.following.filter { $0.audience != .everyone && $0.author.lowercased() != me.lowercased() && $0.date > recent }
        let done = (model.privatePosts?.timelines.values.flatMap(\.activity) ?? []).filter { $0.date > recent }
        privateCursor.date = max(since, fresh.map(\.date).max() ?? since, done.map(\.date).max() ?? since)
        return fresh.map { Self.note($0, closeFriend: model.closeFriends.contains($0.author)) }
            + Self.groupLikes(Self.uncounted(done, counted: countedLikes), encrypted: true)
    }

    static func name(_ username: String, _ display: String?) -> String {
        if let display, !display.trimmingCharacters(in: .whitespaces).isEmpty { return display }
        return "@" + username
    }

    /// `encrypted` for what happened on a Friends or Close-friends post, whose words the alert may only show
    /// when the person lets message text show.
    static func note(_ item: SocialActivity, encrypted: Bool = false) -> AppNotification {
        let who = name(item.username, item.displayName)
        let profile = NotificationTarget(module: .social, kind: "profile", item: item.username)
        let post = item.post.map { NotificationTarget(module: .social, kind: "post", item: $0.uuidString) }
        let quoted = item.postSnippet.map { "\u{201C}\($0)\u{201D}" } ?? ""
        let commentTarget = item.post.map { NotificationTarget(module: .social, kind: "post", item: $0.uuidString, comment: (item.comment ?? item.id).uuidString) }
        let (kind, title, body, target, actions): (NotificationKind, String, String, NotificationTarget, [NotificationAction]) = switch item.kind {
        case .follower: (follower, "\(who) followed you", "", profile, [])
        case .request: (request, "\(who) asked to follow you", "", NotificationTarget(module: .social, kind: "request", item: item.username, event: item.id.uuidString), [.approve])
        case .like: (like, "\(who) liked your post", quoted, post ?? profile, [])
        case .repost: (repost, "\(who) reposted your post", quoted, post ?? profile, [])
        case .comment: (comment, "\(who) commented on your post", item.snippet ?? quoted, commentTarget ?? profile, [])
        case .reply: (comment, "\(who) replied to your comment", item.snippet ?? quoted, commentTarget ?? profile, [])
        }
        return AppNotification(
            id: "social.\(item.kind.rawValue).\(item.id.uuidString.lowercased())", kind: kind, title: title, body: body, isPrivate: encrypted,
            thread: item.post?.uuidString.lowercased() ?? "people", target: target, actions: actions, date: item.date, person: item.username
        )
    }

    static func note(_ post: SocialPost, closeFriend: Bool) -> AppNotification {
        let closeOnly = post.audience == .closeFriends
        let text = [post.title, post.body].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        return AppNotification(
            id: "social.post.\(post.id.uuidString.lowercased())", kind: closeOnly ? closeFriendsPost : friendsPost,
            title: "\(Handle.display(post.author)) shared a \(closeOnly ? "Close-friends" : "Friends") post", body: String(text.prefix(140)),
            isPrivate: true, thread: post.id.uuidString.lowercased(),
            target: NotificationTarget(module: .social, kind: "post", item: post.id.uuidString),
            fromCloseFriend: closeFriend, date: post.date, person: post.groupName == nil ? post.author : nil
        )
    }

    public func badgeCount() -> Int { log.owner == owner ? log.unreadCount(module: .social) : 0 }

    public func prepareToOpen(_ target: NotificationTarget) {
        switch target.kind {
        case "post":
            guard let id = UUID(uuidString: target.item) else { return }
            model.requestedComment = target.comment.flatMap(UUID.init(uuidString:))
            model.requestedPost = id
        case "profile":
            model.requestedProfile = target.item
        case "request":
            model.requestedFollowRequest = target.item
            model.homeRequest = .followRequests
        default:
            break
        }
    }

    public func perform(_ action: NotificationAction, on target: NotificationTarget, text: String?) async {
        await Self.respond(action, target: target, model: model, owner: owner)
    }

    static func respond(_ action: NotificationAction, target: NotificationTarget, model: SocialModel, owner: String?) async {
        guard target.module == .social, target.kind == "request", target.owner == owner,
              owner != nil, model.accountID == owner,
              action == .approve || action == .decline,
              let event = target.event.flatMap(UUID.init(uuidString:)) else { return }
        await model.answerRequest(target.item, approve: action == .approve, event: event)
    }
}
