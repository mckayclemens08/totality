import Foundation

/// Decisions B4 and B5: Social notification grouping and mention-through-mute rules.
public enum NotificationPolicy {
    public enum SocialKind: Sendable, Equatable {
        case like, comment, mention, message
    }

    /// Decision B4: likes group into a summary line per post; comments, mentions, and messages stay instant.
    public static func shouldGroupSocial(_ kind: SocialKind) -> Bool {
        kind == .like
    }

    /// Formats a grouped Social like notification, e.g. "3 new likes on your post".
    public static func groupedLikesTitle(count: Int) -> String {
        let safe = max(1, count)
        return safe == 1 ? "1 new like on your post" : "\(safe) new likes on your post"
    }

    /// Groups Social like events by post ID while keeping comments, mentions, and messages individual.
    public struct SocialEvent: Sendable, Equatable {
        public let id: String
        public let postID: String
        public let kind: SocialKind
        public init(id: String, postID: String, kind: SocialKind) {
            self.id = id; self.postID = postID; self.kind = kind
        }
    }

    public struct GroupedAlert: Sendable, Equatable {
        public let key: String
        public let title: String
        public let count: Int
        public let isGrouped: Bool
    }

    public static func groupSocial(_ events: [SocialEvent]) -> [GroupedAlert] {
        var likesByPost: [String: Int] = [:]
        var likeOrder: [String] = []
        var instant: [GroupedAlert] = []
        for event in events {
            if shouldGroupSocial(event.kind) {
                if likesByPost[event.postID] == nil { likeOrder.append(event.postID) }
                likesByPost[event.postID, default: 0] += 1
            } else {
                let label = switch event.kind {
                case .comment: "New comment on your post"
                case .mention: "You were mentioned"
                case .message: "New message"
                case .like: "1 new like on your post"
                }
                instant.append(GroupedAlert(key: event.id, title: label, count: 1, isGrouped: false))
            }
        }
        let grouped = likeOrder.compactMap { postID -> GroupedAlert? in
            guard let count = likesByPost[postID] else { return nil }
            return GroupedAlert(key: "likes:\(postID)", title: groupedLikesTitle(count: count), count: count, isGrouped: true)
        }
        return instant + grouped
    }

    /// Decision B5: a direct @mention breaks through a muted channel, never through "Mute everything".
    public static func shouldDeliver(isMutedChannel: Bool, isMuteEverything: Bool, isDirectMention: Bool) -> Bool {
        guard !isMuteEverything else { return false }
        if isDirectMention { return true }
        return !isMutedChannel
    }
}
