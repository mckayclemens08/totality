import Foundation
import TotalityCore

extension SocialModel: AlertOpening {
    nonisolated public var module: ModuleID { .social }

    /// Single alert opener for Social (HOME-18, AlertRouter).
    /// Accepts both `"request"` (producer spelling) and `"followRequest"`, shared `"room"` feeds,
    /// profiles, posts, and comments/replies. Never publishes selections on `.notHere`.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        switch target.kind {
        case "room":
            let room = target.item
            guard !room.isEmpty else { return .gone("This shared feed is no longer available.") }
            if let event = target.event, !event.isEmpty {
                let timeline = privatePosts?.timelines[room]
                let mappedID = timeline?.postByEventID[event]
                let targetUUID = mappedID ?? UUID(uuidString: event)
                let match = timeline?.posts.first(where: { post in
                    targetUUID.map { post.id == $0 } ?? false
                }) ?? (following + forYou).first(where: { post in
                    post.room == room && (targetUUID.map { post.id == $0 } ?? false)
                })
                if let match {
                    guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                    guard !blockedAuthors.contains(match.author.lowercased()), !deletedPostIDs.contains(match.id) else {
                        return .gone("This post is no longer available.")
                    }
                    guard postForDetail(match.id)?.room == room else { return .notHere }
                    requestedComment = nil
                    requestedSharedRoom = room
                    activeSharedRoom = room
                    requestedPost = match.id
                    return .opened
                }
                // If the exact event isn't found yet but the authorized room feed exists, open that feed itself.
                if hasSharedRoom(room) || sharedRoomLookup?(room) == true {
                    guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                    requestedSharedRoom = room
                    activeSharedRoom = room
                    requestedPost = nil
                    return .opened
                }
                return .notHere
            }
            if hasSharedRoom(room) || sharedRoomLookup?(room) == true {
                guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                requestedSharedRoom = room
                activeSharedRoom = room
                requestedPost = nil
                return .opened
            }
            return .notHere
        case "request", "followRequest":
            guard !target.item.isEmpty else { return .gone("This request is no longer here.") }
            if !followRequests.contains(target.item), !usesHomeSample {
                if let current = try? await server.profile(target.item), current.followsMe {
                    guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                    requestedProfile = target.item
                    return .opened
                }
                await loadFollowRequests()
            }
            if followRequests.contains(target.item) {
                guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                requestedFollowRequest = target.item
                homeRequest = .followRequests
                return .opened
            }
            return .notHere
        case "profile":
            guard !target.item.isEmpty else { return .gone("This profile isn't available.") }
            guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
            requestedProfile = target.item
            return .opened
        case "post":
            guard let id = UUID(uuidString: target.item) else { return .gone("This post is no longer here.") }
            if deletedPostIDs.contains(id) {
                return .gone("This post was deleted.")
            }
            if post(id) == nil {
                await fetchPost(id)
                guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                if deletedPostIDs.contains(id) {
                    return .gone("This post was deleted.")
                }
            }
            if let found = post(id) {
                guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                if let commentID = target.comment.flatMap(UUID.init(uuidString:)) {
                    let cached = cachedCommentsByPost[id] ?? []
                    if !cached.contains(where: { $0.id == commentID }) {
                        if let loaded = try? await comments(on: found) {
                            guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                            setCachedComments(loaded, for: id)
                        }
                    }
                    guard !Task.isCancelled, isRequestCurrent?(request) ?? true else { return .notHere }
                    guard (cachedCommentsByPost[id] ?? []).contains(where: { $0.id == commentID }) else {
                        return .notHere
                    }
                    requestedPost = id
                    requestedComment = commentID
                    return .opened
                }
                requestedPost = id
                requestedComment = nil
                return .opened
            }
            return .notHere
        default:
            return .gone("This item is no longer available.")
        }
    }
}
