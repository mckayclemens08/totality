import Foundation
import TotalityCore

extension SocialModel: AlertOpening {
    nonisolated public var module: ModuleID { .social }

    /// Single alert opener for Social (HOME-18, AlertRouter).
    /// Selects exact post, comment/reply, profile, or pending follow request by username.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        switch target.kind {
        case "followRequest":
            guard !target.item.isEmpty else { return .gone("This request is no longer here.") }
            if followRequests.contains(target.item) {
                requestedFollowRequest = target.item
                homeRequest = .followRequests
                return .opened
            }
            guard phase == .ready else { return .notHere }
            return .notHere
        case "profile":
            guard !target.item.isEmpty else { return .gone("This profile isn't available.") }
            requestedProfile = target.item
            return .opened
        case "post":
            guard let id = UUID(uuidString: target.item) else { return .gone("This post is no longer here.") }
            if deletedPostIDs.contains(id) {
                return .gone("This post was deleted.")
            }
            if post(id) != nil {
                requestedPost = id
                requestedComment = target.comment.flatMap(UUID.init(uuidString:))
                return .opened
            }
            requestedPost = id
            requestedComment = target.comment.flatMap(UUID.init(uuidString:))
            return .notHere
        default:
            return .gone("This item is no longer available.")
        }
    }
}
