import Foundation

/// Shared-room posts already decrypted on this device in this session, so reading a long room again doesn't
/// decrypt every post again. In memory only, and it belongs to one signed-in Messages session: it goes when
/// that session does.
///
/// It answers only "what does this event say". Who is in the room, which posts were taken back and everyone's
/// roles are still read from the server every time, and a post counts only while its sender still matches.
public final class SharedPostCache: @unchecked Sendable {
    public struct Post: Equatable, Sendable {
        public let sender: String
        /// The post's own type, or nil for a message no module reads.
        public let type: String?
        public let body: String

        public init(sender: String, type: String?, body: String) {
            self.sender = sender
            self.type = type
            self.body = body
        }
    }

    private final class Box {
        let post: Post
        init(_ post: Post) { self.post = post }
    }

    // NSCache is safe from any thread, and lets go of posts when memory runs low.
    private let posts = NSCache<NSString, Box>()

    public init(count: Int = 20_000, bytes: Int = 16 * 1024 * 1024) {
        posts.countLimit = count
        posts.totalCostLimit = bytes
    }

    private func key(_ room: String, _ event: String) -> NSString { "\(room)\n\(event)" as NSString }

    public func post(_ event: String, in room: String, from sender: String) -> Post? {
        guard let post = posts.object(forKey: key(room, event))?.post, post.sender == sender else { return nil }
        return post
    }

    public func keep(_ post: Post, event: String, in room: String) {
        posts.setObject(Box(post), forKey: key(room, event), cost: post.body.utf8.count + 256)
    }
}
