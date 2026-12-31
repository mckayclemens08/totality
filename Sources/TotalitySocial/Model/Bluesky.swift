import CryptoKit
import Foundation

/// Where a Bluesky post shown in Totality came from (issue 303). Public Bluesky posts mix into For you while
/// Totality is small. They're read from Bluesky's public AppView by this iPhone alone: no account, and
/// Totality's server never sees which ones you read. Nothing from Totality ever goes to Bluesky.
public struct BlueskyRef: Hashable, Codable, Sendable {
    /// `at://<did>/app.bsky.feed.post/<rkey>`.
    public let uri: String
    public let cid: String
    public let did: String
    public let handle: String
    public let avatar: URL?
    let threadRoot: BlueskyPostLink

    var postLink: BlueskyPostLink { BlueskyPostLink(uri: uri, cid: cid) }

    public var rkey: String { String(uri.split(separator: "/").last ?? "") }

    /// The post on Bluesky's own site. It names the account by its number, because a handle can pass to someone else.
    public var webURL: URL? {
        URL(string: "https://bsky.app/profile/\(did)/post/\(rkey)")
    }
}

/// The record and exact revision used in a Bluesky reply.
public struct BlueskyPostLink: Codable, Hashable, Sendable {
    public let uri: String
    public let cid: String

    var recordFields: [String: String] { ["uri": uri, "cid": cid] }
}

/// Someone on Bluesky, read-only (mockup screen 8).
public struct BlueskyProfile: Hashable, Sendable {
    public let did: String
    public let handle: String
    public let displayName: String?
    public let bio: String?
    public let avatar: URL?
    public let banner: URL?
    public let posts: Int
    public let followers: Int
    public let following: Int

    public var name: String {
        guard let displayName, !displayName.trimmingCharacters(in: .whitespaces).isEmpty else { return handle }
        return displayName
    }

    public var webURL: URL? { URL(string: "https://bsky.app/profile/\(did)") }
}

/// One reply under a Bluesky post, shown read-only inside Totality (owner, 2026-12-06: "within totality").
public struct BlueskyReply: Identifiable, Hashable, Sendable {
    public var id: String { link.uri }
    let link: BlueskyPostLink
    public let handle: String
    public let name: String
    public let avatar: URL?
    public let body: String
    public let date: Date
    public let likes: Int
}

/// Which Bluesky posts may show (issue 303, my call for quality): original posts only, with at least ten
/// likes, from an author with a profile photo, in this iPhone's language, with text or photos, and with no
/// labels at all on the post or its author. That last rule hides anything Bluesky or its labellers marked
/// (owner: "hide posts with content labels") and authors who asked not to be shown to signed-out viewers.
public enum BlueskyRules {
    public static let leastLikes = 10

    static func qualifies(_ item: BlueskyAPI.FeedItem, languages: Set<String>, hidden: Set<String>) -> Bool {
        let post = item.post
        guard item.reason == nil, post.record.reply == nil else { return false }
        guard (post.likeCount ?? 0) >= leastLikes, post.author.avatarURL != nil else { return false }
        guard post.canShow else { return false }
        guard !hidden.contains(post.author.did) else { return false }
        guard let langs = post.record.langs, langs.contains(where: { languages.contains(language(of: $0)) }) else { return false }
        switch post.embed?.type {
        case nil: return !post.record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "app.bsky.embed.images#view": return !(post.embed?.images ?? []).isEmpty
        default: return false
        }
    }

    /// "en-US" → "en".
    static func language(of tag: String) -> String {
        String(tag.lowercased().prefix { $0 != "-" && $0 != "_" })
    }

    /// The iPhone's own languages, as two-letter codes.
    public static var deviceLanguages: Set<String> {
        Set(Locale.preferredLanguages.map(language(of:)))
    }

    /// Where Bluesky's photos may be fetched from. Anything else in a post's data is ignored.
    static func isImageURL(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.percentEncodedHost == "cdn.bsky.app",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              parts.query == nil, parts.fragment == nil else { return false }
        let path = parts.percentEncodedPath
        return path.range(
            of: #"^/img/(avatar|avatar_thumbnail|banner|feed_fullsize|feed_thumbnail)/plain/did:[a-z0-9]+:[A-Za-z0-9:._-]+/[A-Za-z0-9]+(@(jpeg|png|webp))?$"#,
            options: .regularExpression
        ) != nil
    }

    static let labeler = "did:plc:ar7c4by46qjdydhdevvrndac"

    static func requestLabelers(_ request: inout URLRequest) {
        request.setValue(labeler, forHTTPHeaderField: "atproto-accept-labelers")
    }

    static func verifyLabelers(_ response: HTTPURLResponse) throws {
        let header = response.value(forHTTPHeaderField: "atproto-content-labelers") ?? ""
        let included = header.split(separator: ",").compactMap {
            $0.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
        }
        guard included.contains(labeler) else {
            throw SocialError.failed("Bluesky couldn't confirm its moderation checks.")
        }
    }

    static func canShow(labels: [BlueskyAPI.Label]?) -> Bool { labels?.isEmpty ?? true }

    /// One Bluesky post every this many Totality posts in For you (my call: two Totality posts, then one
    /// from Bluesky). When Totality's posts run out, Bluesky fills the rest.
    public static let nativeBetween = 2

    public static func mix(_ native: [SocialPost], _ bluesky: [SocialPost]) -> [SocialPost] {
        var result: [SocialPost] = []
        var other = bluesky.makeIterator()
        var run = 0
        for post in native {
            result.append(post)
            run += 1
            if run == nativeBetween, let next = other.next() {
                result.append(next)
                run = 0
            }
        }
        while let next = other.next() { result.append(next) }
        return result
    }
}

/// Bluesky's public AppView, read without signing in.
public struct BlueskyClient: Sendable {
    static let base = URL(string: "https://public.api.bsky.app/xrpc/")!
    /// Bluesky's own Discover feed.
    static let discoverFeed = "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot"
    private let load: BlueskyHTTP.Load

    public init(session: URLSession? = nil) {
        self.init(load: { try await BlueskyHTTP.load($0, using: session ?? BlueskyHTTP.session) })
    }

    init(load: @escaping BlueskyHTTP.Load) {
        self.load = load
    }

    /// A page of Discover, filtered to the posts that qualify.
    public func discover(cursor: String? = nil, hidden: Set<String> = [], languages: Set<String> = BlueskyRules.deviceLanguages)
        async throws -> (posts: [SocialPost], cursor: String?) {
        var query = [URLQueryItem(name: "feed", value: Self.discoverFeed), URLQueryItem(name: "limit", value: "60")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        let page: BlueskyAPI.FeedPage = try await get("app.bsky.feed.getFeed", query)
        let posts = page.feed.filter { BlueskyRules.qualifies($0, languages: languages, hidden: hidden) }.compactMap { $0.post.socialPost }
        return (posts, page.cursor)
    }

    /// Someone's recent original posts, for their read-only profile. Labelled posts stay hidden here too.
    public func posts(by actor: String) async throws -> [SocialPost] {
        let page: BlueskyAPI.FeedPage = try await get("app.bsky.feed.getAuthorFeed", [
            URLQueryItem(name: "actor", value: actor), URLQueryItem(name: "limit", value: "30"),
            URLQueryItem(name: "filter", value: "posts_no_replies"),
        ])
        return page.feed.filter { $0.reason == nil && $0.post.record.reply == nil }
            .compactMap { $0.post.socialPost }
    }

    /// Posts by their at-uris, for Saved. Ones that were deleted or labelled since simply don't come back.
    public func posts(_ uris: [String]) async throws -> [SocialPost] {
        var found: [SocialPost] = []
        for chunk in stride(from: 0, to: uris.count, by: 25).map({ Array(uris[$0..<min($0 + 25, uris.count)]) }) {
            let page: BlueskyAPI.PostsPage = try await get("app.bsky.feed.getPosts", chunk.map { URLQueryItem(name: "uris", value: $0) })
            found += page.posts.compactMap(\.socialPost)
        }
        return found
    }

    public func profile(_ actor: String) async throws -> BlueskyProfile? {
        let found: BlueskyAPI.Profile = try await get("app.bsky.actor.getProfile", [URLQueryItem(name: "actor", value: actor)])
        guard BlueskyRules.canShow(labels: found.labels) else { return nil }
        return BlueskyProfile(
            did: found.did, handle: found.handle, displayName: found.displayName, bio: found.description,
            avatar: found.avatar.flatMap(URL.init(string:)).flatMap { BlueskyRules.isImageURL($0) ? $0 : nil },
            banner: found.banner.flatMap(URL.init(string:)).flatMap { BlueskyRules.isImageURL($0) ? $0 : nil },
            posts: found.postsCount ?? 0, followers: found.followersCount ?? 0, following: found.followsCount ?? 0
        )
    }

    /// The direct replies under a post, oldest first, leaving out labelled ones.
    public func replies(to uri: String) async throws -> [BlueskyReply] {
        let thread: BlueskyAPI.ThreadPage = try await get("app.bsky.feed.getPostThread", [
            URLQueryItem(name: "uri", value: uri), URLQueryItem(name: "depth", value: "1"), URLQueryItem(name: "parentHeight", value: "0"),
        ])
        guard thread.thread.post?.canShow == true else { return [] }
        return (thread.thread.replies ?? []).compactMap { node -> BlueskyReply? in
            guard let post = node.post, post.canShow,
                  let date = BlueskyAPI.date(post.record.createdAt) else { return nil }
            return BlueskyReply(
                link: BlueskyPostLink(uri: post.uri, cid: post.cid), handle: post.author.handle, name: post.author.name, avatar: post.author.avatarURL,
                body: post.record.text, date: date, likes: post.likeCount ?? 0
            )
        }
        .sorted { $0.date < $1.date }
    }

    /// A photo or avatar from Bluesky's image server, and nowhere else.
    public func image(_ url: URL) async throws -> Data {
        guard BlueskyRules.isImageURL(url) else { throw SocialError.failed("That photo has a bad address.") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let data = try await fetch(request)
        guard data.count <= MediaLimits.most(.photo) * 2 else { throw SocialError.failed("That photo is too big.") }
        return data
    }

    func get<T: Decodable>(_ method: String, _ query: [URLQueryItem]) async throws -> T {
        var components = URLComponents(url: Self.base.appendingPathComponent(method), resolvingAgainstBaseURL: false)!
        components.queryItems = query
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        BlueskyRules.requestLabelers(&request)
        let data = try await fetch(request, moderated: true)
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw SocialError.failed("Bluesky sent something Totality couldn't read.")
        }
    }

    private func fetch(_ request: URLRequest, moderated: Bool = false) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await load(request)
        } catch let error as URLError where error.code == .cancelled || Task.isCancelled {
            throw CancellationError()
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(error.code) {
            throw SocialError.offline
        } catch {
            throw SocialError.failed("Bluesky didn't answer.")
        }
        guard let response = response as? HTTPURLResponse, response.url == request.url,
              (200..<300).contains(response.statusCode) else {
            throw SocialError.failed("Bluesky didn't answer.")
        }
        if moderated { try BlueskyRules.verifyLabelers(response) }
        return data
    }
}

/// The parts of Bluesky's responses Totality reads. Everything else is ignored.
enum BlueskyAPI {
    static func compactCount(_ count: Int, locale: Locale = .current) -> String {
        count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(locale))
    }

    struct FeedPage: Decodable {
        let feed: [FeedItem]
        let cursor: String?
    }

    struct PostsPage: Decodable {
        let posts: [Post]
    }

    struct ThreadPage: Decodable {
        let thread: ThreadNode
    }

    struct ThreadNode: Decodable {
        let post: Post?
        let replies: [ThreadNode]?
    }

    struct FeedItem: Decodable {
        let post: Post
        /// Set when the entry is a repost, which For you leaves out.
        let reason: Reason?
    }

    struct Reason: Decodable {
        let type: String?
        enum CodingKeys: String, CodingKey { case type = "$type" }
    }

    struct Label: Decodable {
        let val: String
    }

    struct Author: Decodable {
        let did: String
        let handle: String
        let displayName: String?
        let avatar: String?
        let labels: [Label]?

        var name: String {
            guard let displayName, !displayName.trimmingCharacters(in: .whitespaces).isEmpty else { return handle }
            return displayName
        }

        var avatarURL: URL? { avatar.flatMap(URL.init(string:)).flatMap { BlueskyRules.isImageURL($0) ? $0 : nil } }
    }

    struct Record: Decodable {
        let text: String
        let createdAt: String
        let langs: [String]?
        let reply: ReplyRef?
        let labels: SelfLabels?
    }

    struct SelfLabels: Decodable {
        let values: [Label]
    }

    struct ReplyRef: Decodable {
        let root: BlueskyPostLink
    }

    struct Embed: Decodable {
        let type: String?
        let images: [Image]?
        enum CodingKeys: String, CodingKey { case type = "$type", images }
    }

    struct Image: Decodable {
        let fullsize: String
        let thumb: String?
        let alt: String?
        let aspectRatio: AspectRatio?
    }

    struct AspectRatio: Decodable {
        let width: Int
        let height: Int
    }

    struct Post: Decodable {
        let uri: String
        let cid: String
        let author: Author
        let record: Record
        let embed: Embed?
        let replyCount: Int?
        let repostCount: Int?
        let likeCount: Int?
        let indexedAt: String?
        let labels: [Label]?

        var canShow: Bool {
            BlueskyRules.canShow(labels: labels) && BlueskyRules.canShow(labels: author.labels)
                && BlueskyRules.canShow(labels: record.labels?.values)
        }

        /// The post as Social shows it: the same tile as a Totality post, marked as from Bluesky.
        var socialPost: SocialPost? {
            guard canShow, let date = BlueskyAPI.date(record.createdAt) ?? indexedAt.flatMap(BlueskyAPI.date) else { return nil }
            let photos: [PostMedia] = (embed?.images ?? []).prefix(MediaLimits.photos).compactMap { image in
                guard let url = URL(string: image.fullsize), BlueskyRules.isImageURL(url) else { return nil }
                var photo = PostMedia(kind: .photo, path: url.absoluteString, size: 0, width: image.aspectRatio?.width,
                                      height: image.aspectRatio?.height, store: .bluesky)
                if let thumb = image.thumb.flatMap({ URL(string: $0) }), BlueskyRules.isImageURL(thumb) {
                    photo.blueskyThumbnailURL = thumb
                }
                return photo
            }
            var post = SocialPost(
                id: BlueskyAPI.id(for: uri), author: author.handle, authorName: author.displayName, audience: .everyone,
                body: record.text, date: date, likes: likeCount ?? 0, comments: replyCount ?? 0, media: photos
            )
            post.reposts = repostCount ?? 0
            post.bluesky = BlueskyRef(
                uri: uri, cid: cid, did: author.did, handle: author.handle, avatar: author.avatarURL,
                threadRoot: record.reply?.root ?? BlueskyPostLink(uri: uri, cid: cid)
            )
            return post
        }
    }

    struct Profile: Decodable {
        let did: String
        let handle: String
        let displayName: String?
        let description: String?
        let avatar: String?
        let banner: String?
        let followersCount: Int?
        let followsCount: Int?
        let postsCount: Int?
        let labels: [Label]?
    }

    /// A stable ID for a Bluesky post, so Social can keep it in the same lists as its own posts.
    static func id(for uri: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("bluesky:" + uri).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func date(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
