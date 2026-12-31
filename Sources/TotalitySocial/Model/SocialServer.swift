import Foundation
import TotalityCore

public enum SocialError: LocalizedError, Equatable, Sendable {
    case signedOut
    case offline
    case missingPostReceipt
    case postDeliveryUnknown
    case postSubmissionUnavailable
    case noSuchPerson(String)
    case refused(String)
    case failed(String)

    public var errorDescription: String? { message }

    public var message: String {
        switch self {
        case .postSubmissionUnavailable: "Social posting is temporarily unavailable."
        case .postDeliveryUnknown: "Social lost the connection before it could confirm the post. Check your profile before trying again."
        case .missingPostReceipt: "The server accepted the post but did not return a link. Check your profile before trying again."
        case .signedOut: "Sign in to use Social."
        case .offline: "You're offline. Showing what's on this phone."
        case .noSuchPerson(let name): "There's no one called \(Handle.display(name))."
        case .refused(let reason): reason
        case .failed(let reason): reason
        }
    }
}

/// Social's public side on Totality's server: public posts, follows, likes and comments (issue 149). It
/// never carries a Friends or Close-friends post: those go through `PrivatePosts`.
/// How many posts the server sends at a time.
public enum SocialPage {
    public static let size = 30
}

public protocol SocialServer: Sendable {
    func me() async throws -> String
    func forYou(tag: String?) async throws -> [SocialPost]
    func following(before: Date?) async throws -> [SocialPost]
    func posts(by username: String, before: Date?) async throws -> [SocialPost]
    func post(_ id: UUID) async throws -> SocialPost?
    /// Those of these posts this person may still see, in one request.
    func posts(withIDs ids: [UUID]) async throws -> [SocialPost]
    func publish(title: String?, body: String, tags: [String], media: [PostMedia]) async throws -> UUID
    func publish(title: String?, body: String, tags: [String], media: [PostMedia], submissionID: UUID) async throws -> UUID
    /// `group` is the page it goes out under, for a new article. The server refuses one you may not publish for.
    func publishArticle(title: String, subtitle: String, body: String, tags: [String], media: [PostMedia], replacing: UUID?, group: UUID?) async throws -> UUID
    func articleSubscription(_ handle: String, subscribe: Bool?) async throws -> Bool
    func unpublishArticle(_ id: UUID) async throws
    /// Puts one file in your folder on Totality's media server and returns its path. A file for an
    /// encrypted post is already sealed when it gets here.
    func uploadMedia(_ data: Data, contentType: String, store: PostMedia.Store) async throws -> String
    /// A file as stored, from wherever `item.store` says: readable for a public post, sealed for the others.
    func media(_ item: PostMedia) async throws -> Data
    /// Removes your own files, and throws if any of them couldn't be removed, so the caller can try again.
    /// Files in someone else's folder are skipped: they were never yours to remove.
    func removeMedia(_ items: [PostMedia]) async throws
    func delete(_ id: UUID) async throws
    /// Whether this server keeps a post's earlier words, which an edit of a public post needs.
    func keepsPostVersions() async -> Bool
    /// Changes your public post's words. Who can see it isn't sent, so it can't change.
    func edit(_ id: UUID, title: String?, body: String, tags: [String]) async throws
    /// Earlier words, newest first.
    func versions(of id: UUID) async throws -> [PostVersion]
    func setLiked(_ liked: Bool, post: UUID) async throws
    func comments(on post: UUID) async throws -> [SocialComment]
    func comment(_ body: String, on post: UUID, replyingTo parent: UUID?) async throws
    /// Removes a comment for everyone. Row policy: its author, or the post's owner.
    func deleteComment(_ id: UUID) async throws
    func profile(_ username: String) async throws -> SocialProfile?
    func setFollowing(_ follow: Bool, _ username: String) async throws
    /// People you follow who follow you back.
    func friends() async throws -> [String]
    func followers(of username: String) async throws -> [String]
    func followed(by username: String) async throws -> [String]
    /// A page of someone's Followers (or Following), newest first, each with how you relate to them.
    /// A private account's lists come back empty unless you're it or one of its approved followers.
    func people(of username: String, followers: Bool, query: String?, after: PeopleCursor?, limit: Int) async throws -> [SocialPerson]
    func markSeen(_ posts: [UUID], notInterested: Bool) async throws
    func topTags() async throws -> [String]
    func searchPeople(_ query: String) async throws -> [SocialProfile]
    /// The top tags with how many posts each has had in the last 30 days.
    func tagCounts() async throws -> [String: Int]

    // Safety (issue 149 §6)
    func settings() async throws -> SocialSettings
    func save(_ settings: SocialSettings) async throws
    func followRequests() async throws -> [String]
    func approveFollower(_ username: String) async throws
    func pendingRequest(_ username: String, id: UUID) async throws -> Bool
    func declineRequest(_ username: String, id: UUID) async throws
    func removeFollower(_ username: String) async throws
    func setMuted(_ muted: Bool, _ person: UUID) async throws
    func setBlocked(_ blocked: Bool, _ person: UUID) async throws
    /// Everyone you blocked in Social, by username. Someone who also blocked you isn't named.
    func blockedPeople() async throws -> [String: UUID]
    func report(_ username: String, post: UUID?, comment: UUID?, reason: String) async throws

    // Saves
    func setSaved(_ saved: Bool, post: UUID) async throws
    func saved() async throws -> [SocialPost]

    // Reposts (public posts only). `following` and `posts(by:)` already include them, marked `repostedBy`.
    func setReposted(_ reposted: Bool, post: UUID) async throws

    // Stories (issue 149, owner's answer 3). Only public ones; the others go through `PrivatePosts`.
    /// Your public stories and those of people you follow, still inside their day.
    func stories() async throws -> [SocialStory]
    func postStory(kind: SocialStory.Kind, text: String, background: StoryBackground?, media: [PostMedia]) async throws -> UUID
    func deleteStory(_ id: UUID) async throws
    /// Tells the author you opened one of their stories, public or encrypted. Only they can read it.
    func viewStory(_ id: UUID, author: String) async throws
    /// Who opened one of your stories, newest first.
    func storyViewers(_ id: UUID) async throws -> [String]

    // Bluesky (issue 303): only what you saved and whom you hid, both private to you.
    func blueskyActivity(_ list: BlueskyActivity.List, owner: UUID) async throws -> [BlueskyActivity.Row]
    func addBlueskyActivity(_ row: BlueskyActivity.Row, to list: BlueskyActivity.List, owner: UUID) async throws
    func removeBlueskyActivity(_ digest: UUID, from list: BlueskyActivity.List, owner: UUID) async throws
}

extension SocialServer {
    public func tagCounts() async throws -> [String: Int] { [:] }
}

/// `SocialServer` over Supabase's REST interface. Everything is a call to one of the `social_*` functions
/// or a write the row rules allow, made with the signed-in person's own token, so the server decides what
/// they may see. Nothing here logs.
public extension SocialServer {
    func keepsPostVersions() async -> Bool { false }
    func edit(_ id: UUID, title: String?, body: String, tags: [String]) async throws { throw SocialError.failed("This post can't be edited yet.") }
    func versions(of id: UUID) async throws -> [PostVersion] { [] }
    func deleteComment(_ id: UUID) async throws { throw SocialError.failed("Couldn't delete that comment.") }

    func publish(title: String?, body: String, tags: [String], media: [PostMedia], submissionID: UUID) async throws -> UUID {
        try await publish(title: title, body: body, tags: tags, media: media)
    }

    /// A post with text only.
    func publish(title: String?, body: String, tags: [String]) async throws -> UUID {
        try await publish(title: title, body: body, tags: tags, media: [])
    }

    /// A post's file, on the shelf that keeps it.
    func uploadMedia(_ data: Data, contentType: String) async throws -> String {
        try await uploadMedia(data, contentType: contentType, store: .totality)
    }

    func blueskyActivity(_ list: BlueskyActivity.List, owner: UUID) async throws -> [BlueskyActivity.Row] { [] }
    func addBlueskyActivity(_ row: BlueskyActivity.Row, to list: BlueskyActivity.List, owner: UUID) async throws {}
    func removeBlueskyActivity(_ digest: UUID, from list: BlueskyActivity.List, owner: UUID) async throws {}
}

public struct RestSocialServer: SocialServer {
    let base: URL
    let key: String
    let token: @Sendable () async throws -> String
    let username: @Sendable () async -> String?
    let session: URLSession
    /// Totality's own media server, `server/social-media/`.
    let mediaBase: URL
    /// The story shelf on the same server, whose files go after a day.
    let storyBase: URL
    public static let standardMediaBase = URL(string: "https://usetotality.com/social/media/")!
    public static let standardStoryBase = URL(string: "https://usetotality.com/social/stories/")!

    public init(
        base: URL, publishableKey: String, session: URLSession = .shared, mediaBase: URL = RestSocialServer.standardMediaBase,
        storyBase: URL = RestSocialServer.standardStoryBase,
        token: @escaping @Sendable () async throws -> String, username: @escaping @Sendable () async -> String?
    ) {
        self.base = base
        self.mediaBase = mediaBase
        self.storyBase = storyBase
        key = publishableKey
        self.token = token
        self.username = username
        self.session = session
    }

    // MARK: Rows as the server sends them

    struct PostRow: Decodable {
        let id: UUID
        let handle: String
        let display_name: String?
        let title: String?
        let body: String
        let tags: [String]
        let created_at: String
        let edited_at: String?
        let likes: Int?
        let comments: Int
        let liked: Bool
        let reason: String?
        let saved: Bool?
        let media: [PostMedia]?
        let article_subtitle: String?
        let group_name: String?

        var post: SocialPost {
            var post = SocialPost(
                id: id, author: handle, authorName: display_name, audience: .everyone, title: title, body: body, tags: tags,
                date: RestSocialServer.date(created_at) ?? .distantPast, edited: edited_at != nil, likes: likes ?? 0,
                comments: comments, liked: liked, reason: (reason?.isEmpty ?? true) ? nil : reason
            )
            post.articleSubtitle = article_subtitle
            if article_subtitle != nil, let name = group_name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { post.groupName = name }
            post.likesHidden = likes == nil
            post.saved = saved ?? false
            // A public row never carries keys; drop anything that claims to.
            let media = (media ?? []).filter { !$0.isSealed }
            if MediaLimits.problem(media, encrypted: false) == nil { post.media = media }
            return post
        }
    }

    struct CommentRow: Decodable {
        let id: UUID
        let parent_id: UUID?
        let handle: String
        let display_name: String?
        let body: String
        let created_at: String
    }

    struct ProfileRow: Decodable {
        let id: UUID?
        let handle: String
        let display_name: String?
        let bio: String?
        let avatar_key: String?
        let posts: Int
        let followers: Int
        let following: Int
        let i_follow: Bool
        let follows_me: Bool
        let requested: Bool?
        let private_account: Bool?
        let muted: Bool?
        let can_comment: Bool?
        let can_message: Bool?
        let links: [String]?
        let background_key: String?
    }

    struct SettingsRow: Decodable {
        let who_can_comment: String
        let who_can_message: String
        let private_account: Bool
        let hide_like_counts: Bool
    }

    struct HandleRow: Decodable {
        let handle: String
        let display_name: String?
    }

    struct PersonRow: Decodable {
        let id: UUID?
        let handle: String
        let display_name: String?
        let avatar_key: String?
        let followed_at: String
        let i_follow: Bool
        let follows_me: Bool
        let requested: Bool
        let muted: Bool?
    }

    struct TagRow: Decodable {
        let tag: String
        var posts: Int? = nil
    }
    struct IDRow: Decodable { let id: UUID }

    static func date(_ text: String) -> Date? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        // Postgres sends microseconds, which the formatter may not take: drop the fraction and try again.
        let trimmed = text.replacingOccurrences(of: " ", with: "T")
            .replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression)
        return plain.date(from: trimmed) ?? plain.date(from: trimmed.replacingOccurrences(of: "+00$", with: "Z", options: .regularExpression))
    }

    static func text(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    // MARK: Requests

    func request(_ path: String, method: String = "POST", query: [URLQueryItem] = [], body: Any? = nil, prefer: String? = nil, confirmsPost: Bool = false) async throws -> Data {
        var components = URLComponents(url: base.appendingPathComponent("rest/v1/" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await send(request, signedIn: true, confirmsPost: confirmsPost)
    }

    func send(_ request: URLRequest, signedIn: Bool, timeout: TimeInterval = 20, toSupabase: Bool = true, confirmsPost: Bool = false) async throws -> Data {
        var request = request
        request.timeoutInterval = timeout
        if toSupabase { request.setValue(key, forHTTPHeaderField: "apikey") }
        if signedIn {
            let token: String
            do { token = try await self.token() } catch { throw SocialError.signedOut }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled || Task.isCancelled {
            // A screen reloading over itself cancels the older request. That's not Social failing.
            _ = error
            throw CancellationError()
        } catch let error as URLError where confirmsPost && [.networkConnectionLost, .timedOut].contains(error.code) {
            throw SocialError.postDeliveryUnknown
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .dataNotAllowed].contains(error.code) {
            throw SocialError.offline
        } catch {
            throw SocialError.failed("Social didn't answer. Try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if confirmsPost, status == 404,
           let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           payload["code"] as? String == "PGRST202" {
            throw SocialError.postSubmissionUnavailable
        }
        guard (200..<300).contains(status) else {
            if let refusal = Self.articleRefusal(data) { throw refusal }
            throw Self.error(status: status, data: data)
        }
        return data
    }

    /// The Supabase bucket that held posts' photos and audio before they moved to Totality's own server.
    /// Older posts' files are still read from it and removed from it; nothing new goes there.
    static let bucket = "social-media"

    /// The signed-in account's ID, the `sub` of its token, which names its folder in the bucket.
    static func account(fromToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var text = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text),
              let sub = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["sub"] as? String,
              let id = UUID(uuidString: sub) else { return nil }
        return id.uuidString.lowercased()
    }

    /// What the server says when an article can't go out under a group's page.
    static func articleRefusal(_ data: Data) -> ArticleRefusal? {
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? ""
        guard message.hasPrefix("group page:") else { return nil }
        return message.contains("private account") ? .privateAccount : .notAPublisher
    }

    /// The server's refusal in plain words. Its own text is only matched, never shown, so nothing it says
    /// reaches the screen unchecked.
    static func error(status: Int, data: Data) -> SocialError {
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? ""
        if status == 401 { return .signedOut }
        if message.contains("too many posts") { return .refused("That's a lot of posts this hour. Try again later.") }
        if message.contains("too many comments") { return .refused("That's a lot of comments this hour. Try again later.") }
        if message.contains("too many stories") { return .refused("That's a lot of stories today. Try again tomorrow.") }
        if message.contains("too many follows") { return .refused("You've followed a lot of people today. Try again tomorrow.") }
        if message.contains("no such user") { return .refused("That person isn't on Totality.") }
        if message.contains("yourself") { return .refused("You can't follow yourself.") }
        if message.contains("duplicate") { return .refused("Already done.") }
        if status == 413 || message.contains("exceeded the maximum allowed size") { return .refused("That file is too big to post.") }
        if status == 415 { return .refused("That file isn't a photo or clip Social can post.") }
        if status == 429 { return .refused("That's a lot of photos and clips today. Try again tomorrow.") }
        if status == 507 { return .refused("There's no room for more photos and clips just now. Try again later.") }
        if status == 403 { return .refused("That file isn't yours to change.") }
        if message.contains("row-level security") { return .refused("That post isn't available any more.") }
        return .failed("Social couldn't do that just now. Try again.")
    }

    func rpc<Row: Decodable>(_ name: String, _ args: [String: Any] = [:], as: Row.Type) async throws -> [Row] {
        let data = try await request("rpc/" + name, body: args)
        do { return try JSONDecoder().decode([Row].self, from: data) } catch {
            throw SocialError.failed("Social sent something this version can't read.")
        }
    }

    func call(_ name: String, _ args: [String: Any] = [:]) async throws {
        _ = try await request("rpc/" + name, body: args)
    }

    // MARK: SocialServer

    public func me() async throws -> String {
        guard let name = await username() else { throw SocialError.signedOut }
        return name
    }

    public func forYou(tag: String?) async throws -> [SocialPost] {
        await withRepostCounts(try await rpc("social_for_you", ["p_limit": 30, "p_tag": tag ?? NSNull()], as: PostRow.self).map(\.post))
    }

    public func following(before: Date?) async throws -> [SocialPost] {
        let posts = try await rpc("social_following_feed", ["p_before": before.map(Self.text) ?? NSNull(), "p_limit": 30], as: PostRow.self).map(\.post)
        // Reposts are an extra; if they don't load, Following still shows the posts.
        let reposts = (try? await rpc("social_reposts_feed", ["p_before": before.map(Self.text) ?? NSNull(), "p_limit": 30], as: RepostRow.self))?.compactMap(\.entry) ?? []
        return await withRepostCounts(Self.merged(posts, reposts, pageSize: 30))
    }

    public func posts(by username: String, before: Date?) async throws -> [SocialPost] {
        let args: [String: Any] = ["p_handle": username, "p_before": before.map(Self.text) ?? NSNull(), "p_limit": SocialPage.size]
        let posts = try await rpc("social_posts_by", args, as: PostRow.self).map(\.post)
        let reposts = (try? await rpc("social_reposts_by", args, as: RepostRow.self))?.compactMap(\.entry) ?? []
        // An author cannot repost their own posts, so these lists are disjoint. Taking
        // a full combined page keeps the profile cursor valid even when one list dominates it.
        let page = (posts + reposts).sorted { $0.feedDate > $1.feedDate }.prefix(SocialPage.size)
        return await withRepostCounts(Array(page))
    }

    public func posts(withIDs ids: [UUID]) async throws -> [SocialPost] {
        let wanted = ids.map { $0.uuidString.lowercased() }
        let posts = try await rpc("social_posts_with", ["p_ids": wanted], as: PostRow.self).map(\.post)
        return await withRepostCounts(posts)
    }

    public func post(_ id: UUID) async throws -> SocialPost? {
        guard let post = try await rpc("social_post", ["p_id": id.uuidString.lowercased()], as: PostRow.self).first?.post else { return nil }
        return await withRepostCounts([post]).first
    }

    public func publish(title: String?, body: String, tags: [String], media: [PostMedia]) async throws -> UUID {
        let items = try JSONSerialization.jsonObject(with: JSONEncoder().encode(media.map(\.forServer)))
        let data = try await request("social_posts", query: [URLQueryItem(name: "select", value: "id")],
                                     body: ["title": title ?? NSNull(), "body": body, "tags": tags, "media": items], prefer: "return=representation", confirmsPost: true)
        guard let row = try? JSONDecoder().decode([IDRow].self, from: data).first else {
            throw SocialError.missingPostReceipt
        }
        return row.id
    }

    public func publish(title: String?, body: String, tags: [String], media: [PostMedia], submissionID: UUID) async throws -> UUID {
        let items = try JSONSerialization.jsonObject(with: JSONEncoder().encode(media.map(\.forServer)))
        let data: Data
        do {
            data = try await request("rpc/social_submit_post", body: [
                "p_submission_id": submissionID.uuidString.lowercased(),
                "p_title": title ?? NSNull(), "p_body": body, "p_tags": tags, "p_media": items,
            ], confirmsPost: true)
        } catch SocialError.postSubmissionUnavailable {
            // Legacy server, before the submission endpoint exists. It did not accept the RPC.
            return try await publish(title: title, body: body, tags: tags, media: media)
        }
        guard let id = try? JSONDecoder().decode(UUID.self, from: data) else {
            throw SocialError.missingPostReceipt
        }
        return id
    }

    public func publishArticle(title: String, subtitle: String, body: String, tags: [String], media: [PostMedia], replacing: UUID?, group: UUID?) async throws -> UUID {
        let items = try JSONSerialization.jsonObject(with: JSONEncoder().encode(media.map(\.forServer)))
        var body: [String: Any] = ["title": title, "article_subtitle": subtitle, "body": body, "tags": tags, "media": items]
        // Only when there is one, so a server from before groups could publish still takes everything else.
        if replacing == nil, let group { body["group_page_id"] = group.uuidString.lowercased() }
        var query = [URLQueryItem(name: "select", value: "id")]
        if let replacing {
            query.append(URLQueryItem(name: "id", value: "eq.\(replacing.uuidString.lowercased())"))
            // The group's owner may have taken it down since. Changing it then would change nothing anyone sees.
            query.append(URLQueryItem(name: "article_unpublished_at", value: "is.null"))
        }
        let data = try await request("social_posts", method: replacing == nil ? "POST" : "PATCH",
                                     query: query, body: body, prefer: "return=representation")
        guard let row = try JSONDecoder().decode([IDRow].self, from: data).first else {
            if replacing != nil { throw ArticleRefusal.takenDown }
            throw SocialError.failed("The article couldn’t be saved.")
        }
        return row.id
    }

    public func articleSubscription(_ handle: String, subscribe: Bool?) async throws -> Bool {
        var body: [String: Any] = ["p_handle": handle]
        if let subscribe { body["p_subscribe"] = subscribe }
        let data = try await request("rpc/article_subscription", body: body)
        return try JSONDecoder().decode(Bool.self, from: data)
    }

    public func articleMail() async throws -> [ArticleInboxItem] {
        let data = try await request("rpc/article_mail", body: [:])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([ArticleInboxItem].self, from: data)
    }

    public func unpublishArticle(_ id: UUID) async throws {
        try await call("social_unpublish_article", ["p_id": id.uuidString.lowercased()])
    }

    public func uploadMedia(_ data: Data, contentType: String, store: PostMedia.Store) async throws -> String {
        let most = contentType == "image/jpeg" || contentType == "audio/mp4" ? MediaLimits.most(.photo) : MediaLimits.most(.video)
        guard data.count <= most else { throw SocialError.refused("That file is too big to post.") }
        let account = try await myAccount()
        let path = account + "/" + UUID().uuidString.lowercased()
        var request = URLRequest(url: shelf(store).appendingPathComponent(path))
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        // A video can take a while on a slow connection.
        _ = try await send(request, signedIn: true, timeout: data.count > MediaLimits.fileBytes ? 600 : 60, toSupabase: false)
        return path
    }

    func shelf(_ store: PostMedia.Store) -> URL { store == .stories ? storyBase : mediaBase }

    public func media(_ item: PostMedia) async throws -> Data {
        guard Self.isMediaPath(item.path) else { throw SocialError.failed("That file has a bad address.") }
        let data: Data
        switch item.store {
        case .totality, .stories:
            // Signed in, so a file can't be hotlinked from elsewhere on the web.
            data = try await send(URLRequest(url: shelf(item.store ?? .totality).appendingPathComponent(item.path)), signedIn: true,
                                  timeout: item.kind == .video ? 600 : 60, toSupabase: false)
        case .bluesky:
            throw SocialError.failed("That photo is on Bluesky.")
        case nil:
            data = try await send(URLRequest(url: base.appendingPathComponent("storage/v1/object/public/\(Self.bucket)/" + item.path)),
                                  signedIn: false, timeout: 60)
        }
        guard data.count <= MediaLimits.most(item.kind) else { throw SocialError.failed("That file is bigger than Social allows.") }
        return data
    }

    public func removeMedia(_ items: [PostMedia]) async throws {
        guard !items.isEmpty else { return }
        let account = try await myAccount()
        let mine = items.filter { $0.folder == account && Self.isMediaPath($0.path) }
        for item in mine where item.store != nil {
            var request = URLRequest(url: shelf(item.store ?? .totality).appendingPathComponent(item.path))
            request.httpMethod = "DELETE"
            _ = try await send(request, signedIn: true, toSupabase: false)
        }
        let legacy = mine.filter { $0.store == nil }.map(\.path)
        guard !legacy.isEmpty else { return }
        var request = URLRequest(url: base.appendingPathComponent("storage/v1/object/\(Self.bucket)"))
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["prefixes": legacy])
        _ = try await send(request, signedIn: true)
    }

    static func isMediaPath(_ path: String) -> Bool {
        MediaLimits.path.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }

    /// The signed-in account's ID, which names its folder.
    func myAccount() async throws -> String {
        let token: String
        do { token = try await self.token() } catch { throw SocialError.signedOut }
        guard let account = Self.account(fromToken: token) else { throw SocialError.signedOut }
        return account
    }

    private struct VersionRow: Decodable {
        let title: String?
        let body: String
        let created_at: String
    }

    public func keepsPostVersions() async -> Bool {
        let query = [URLQueryItem(name: "select", value: "id"), URLQueryItem(name: "limit", value: "1")]
        return (try? await request("social_post_versions", method: "GET", query: query)) != nil
    }

    public func edit(_ id: UUID, title: String?, body: String, tags: [String]) async throws {
        let query = [URLQueryItem(name: "select", value: "id"), URLQueryItem(name: "id", value: "eq.\(id.uuidString.lowercased())")]
        let data = try await request("social_posts", method: "PATCH", query: query,
                                     body: ["title": title ?? NSNull(), "body": body, "tags": tags], prefer: "return=representation")
        // The row policy changes nothing, without an error, for a post that's gone or isn't yours.
        guard (try? JSONDecoder().decode([IDRow].self, from: data).first) != nil else {
            throw SocialError.refused("That post isn't available any more.")
        }
    }

    public func versions(of id: UUID) async throws -> [PostVersion] {
        let query = [URLQueryItem(name: "select", value: "title,body,created_at"),
                     URLQueryItem(name: "post_id", value: "eq.\(id.uuidString.lowercased())"),
                     URLQueryItem(name: "order", value: "created_at.desc")]
        let data = try await request("social_post_versions", method: "GET", query: query)
        return try JSONDecoder().decode([VersionRow].self, from: data).map {
            PostVersion(title: $0.title, body: $0.body, date: Self.date($0.created_at) ?? .distantPast)
        }
    }

    public func delete(_ id: UUID) async throws {
        _ = try await request("social_posts", method: "DELETE", query: [URLQueryItem(name: "id", value: "eq.\(id.uuidString.lowercased())")])
    }

    public func deleteComment(_ id: UUID) async throws {
        _ = try await request("social_comments", method: "DELETE", query: [URLQueryItem(name: "id", value: "eq.\(id.uuidString.lowercased())")])
    }

    public func setLiked(_ liked: Bool, post: UUID) async throws {
        let id = post.uuidString.lowercased()
        if liked {
            do {
                _ = try await request("social_likes", body: ["post_id": id])
            } catch SocialError.refused("Already done.") {}
        } else {
            _ = try await request("social_likes", method: "DELETE", query: [URLQueryItem(name: "post_id", value: "eq.\(id)")])
        }
    }

    public func comments(on post: UUID) async throws -> [SocialComment] {
        try await rpc("social_comments_of", ["p_post": post.uuidString.lowercased()], as: CommentRow.self).map {
            SocialComment(id: $0.id, parent: $0.parent_id, author: $0.handle, authorName: $0.display_name, body: $0.body, date: Self.date($0.created_at) ?? .distantPast)
        }
    }

    public func comment(_ body: String, on post: UUID, replyingTo parent: UUID?) async throws {
        _ = try await request("social_comments", body: [
            "post_id": post.uuidString.lowercased(), "parent_id": parent?.uuidString.lowercased() ?? NSNull(), "body": body,
        ])
    }

    public func profile(_ username: String) async throws -> SocialProfile? {
        try await rpc("social_profile", ["p_handle": username], as: ProfileRow.self).first.map {
            var p = SocialProfile(username: $0.handle, displayName: $0.display_name, bio: $0.bio, photoKey: $0.avatar_key, posts: $0.posts,
                                  followers: $0.followers, following: $0.following, iFollow: $0.i_follow, followsMe: $0.follows_me)
            p.id = $0.id
            p.requested = $0.requested ?? false
            p.privateAccount = $0.private_account ?? false
            p.confirmedPublicAccount = $0.private_account.map { !$0 }
            p.muted = $0.muted ?? false
            p.links = $0.links ?? []
            p.backgroundKey = $0.background_key
            p.canComment = $0.can_comment ?? true
            p.canMessage = $0.can_message ?? true
            return p
        }
    }

    public func setFollowing(_ follow: Bool, _ username: String) async throws {
        try await call(follow ? "social_follow" : "social_unfollow", ["p_handle": username])
    }

    public func friends() async throws -> [String] {
        try await rpc("social_friends", as: HandleRow.self).map(\.handle)
    }

    public func followers(of username: String) async throws -> [String] {
        try await rpc("social_people", ["p_handle": username, "p_followers": true], as: HandleRow.self).map(\.handle)
    }

    public func followed(by username: String) async throws -> [String] {
        try await rpc("social_people", ["p_handle": username, "p_followers": false], as: HandleRow.self).map(\.handle)
    }

    public func people(of username: String, followers: Bool, query: String?, after: PeopleCursor?, limit: Int) async throws -> [SocialPerson] {
        try await rpc("social_people", [
            "p_handle": username, "p_followers": followers, "p_query": query ?? NSNull(),
            "p_before_at": after?.followedAt ?? NSNull(), "p_before_handle": after?.username ?? NSNull(), "p_limit": limit,
        ], as: PersonRow.self).map {
            SocialPerson(username: $0.handle, displayName: $0.display_name, photoKey: $0.avatar_key, followedAt: $0.followed_at,
                         iFollow: $0.i_follow, followsMe: $0.follows_me, requested: $0.requested, muted: $0.muted ?? false, accountID: $0.id)
        }
    }

    public func markSeen(_ posts: [UUID], notInterested: Bool) async throws {
        guard !posts.isEmpty else { return }
        try await call("social_mark_seen", ["p_posts": posts.map { $0.uuidString.lowercased() }, "p_not_interested": notInterested])
    }

    public func topTags() async throws -> [String] {
        try await rpc("social_top_tags", as: TagRow.self).map(\.tag)
    }

    public func tagCounts() async throws -> [String: Int] {
        try await rpc("social_top_tags", as: TagRow.self).reduce(into: [:]) { $0[$1.tag] = $1.posts }
    }

    public func searchPeople(_ query: String) async throws -> [SocialProfile] {
        try await rpc("social_search_people", ["p_query": query], as: HandleRow.self).map {
            SocialProfile(username: $0.handle, displayName: $0.display_name, bio: nil)
        }
    }

    // MARK: Safety

    public func settings() async throws -> SocialSettings {
        guard let row = try await rpc("social_my_settings", as: SettingsRow.self).first else { return SocialSettings() }
        return SocialSettings(
            whoCanComment: Reach(rawValue: row.who_can_comment) ?? .anyone, whoCanMessage: Reach(rawValue: row.who_can_message) ?? .anyone,
            privateAccount: row.private_account, hideLikeCounts: row.hide_like_counts
        )
    }

    public func save(_ settings: SocialSettings) async throws {
        try await call("social_set_settings", [
            "p_who_can_comment": settings.whoCanComment.rawValue, "p_who_can_message": settings.whoCanMessage.rawValue,
            "p_private_account": settings.privateAccount, "p_hide_like_counts": settings.hideLikeCounts,
        ])
    }

    public func followRequests() async throws -> [String] {
        try await rpc("social_follow_requests", as: HandleRow.self).map(\.handle)
    }

    private func pendingFilters(_ username: String, id: UUID) async throws -> [URLQueryItem] {
        guard let actor = try await profile(username)?.id else { throw SocialError.noSuchPerson(username) }
        // Only the two endpoints can see a pending edge. The actor must be the other endpoint.
        guard let me = await self.username(), me.lowercased() != username.lowercased(),
              let recipient = try await profile(me)?.id else { throw SocialError.signedOut }
        return [URLQueryItem(name: "id", value: "eq." + id.uuidString),
                URLQueryItem(name: "owner_id", value: "eq." + actor.uuidString),
                URLQueryItem(name: "followee_id", value: "eq." + recipient.uuidString),
                URLQueryItem(name: "approved", value: "eq.false")]
    }

    public func pendingRequest(_ username: String, id: UUID) async throws -> Bool {
        let filters = try await pendingFilters(username, id: id)
        let data = try await request("social_follows", method: "GET", query: filters + [.init(name: "select", value: "id")])
        return try JSONDecoder().decode([[String: UUID]].self, from: data).first?["id"] == id
    }

    public func declineRequest(_ username: String, id: UUID) async throws {
        let filters = try await pendingFilters(username, id: id)
        _ = try await request("social_follows", method: "DELETE", query: filters)
    }

    public func approveFollower(_ username: String) async throws { try await call("social_approve_follower", ["p_handle": username]) }
    public func removeFollower(_ username: String) async throws { try await call("social_remove_follower", ["p_handle": username]) }

    public func setMuted(_ muted: Bool, _ person: UUID) async throws {
        let id = person.uuidString.lowercased()
        if muted {
            do { _ = try await request("social_mutes", body: ["muted_id": id]) } catch SocialError.refused("Already done.") {}
        } else {
            _ = try await request("social_mutes", method: "DELETE", query: [URLQueryItem(name: "muted_id", value: "eq.\(id)")])
        }
    }

    public func blockedPeople() async throws -> [String: UUID] {
        struct Contact: Decodable { let peer_id: UUID? }
        struct Person: Decodable { let id: UUID, handle: String }
        let contacts = try await JSONDecoder().decode([Contact].self, from: request("contacts", method: "GET", query: [
            URLQueryItem(name: "select", value: "peer_id"), URLQueryItem(name: "state", value: "eq.blocked"),
        ]))
        let ids = contacts.compactMap(\.peer_id)
        var found: [String: UUID] = [:]
        // A long list goes in parts, so the query stays a sensible length.
        for start in stride(from: 0, to: ids.count, by: 100) {
            let part = ids[start..<min(start + 100, ids.count)].map { $0.uuidString.lowercased() }.joined(separator: ",")
            let people = try await JSONDecoder().decode([Person].self, from: request("profiles", method: "GET", query: [
                URLQueryItem(name: "select", value: "id,handle"), URLQueryItem(name: "id", value: "in.(\(part))"),
            ]))
            for person in people { found[person.handle.lowercased()] = person.id }
        }
        return found
    }

    /// This covers Social and sharing. `BlockList` carries it to Messages, whose blocks live on the chat server.
    public func setBlocked(_ blocked: Bool, _ person: UUID) async throws {
        let id = person.uuidString.lowercased()
        if blocked {
            try await call("block_contact", ["p_peer": id])
        } else {
            _ = try await request("contacts", method: "DELETE", query: [
                URLQueryItem(name: "peer_id", value: "eq.\(id)"), URLQueryItem(name: "state", value: "eq.blocked"),
            ])
        }
    }

    /// Works even for someone who blocked you first, whose profile you can't see.
    public func setBlocked(_ blocked: Bool, username: String) async throws {
        try await call("social_set_blocked", ["p_handle": username, "p_blocked": blocked])
    }

    public func report(_ username: String, post: UUID?, comment: UUID?, reason: String) async throws {
        try await call("social_report", [
            "p_handle": username, "p_post": post?.uuidString.lowercased() ?? NSNull(),
            "p_comment": comment?.uuidString.lowercased() ?? NSNull(), "p_reason": reason,
        ])
    }

    // MARK: Saves

    public func setSaved(_ saved: Bool, post: UUID) async throws {
        let id = post.uuidString.lowercased()
        if saved {
            do { _ = try await request("social_saves", body: ["post_id": id]) } catch SocialError.refused("Already done.") {}
        } else {
            _ = try await request("social_saves", method: "DELETE", query: [URLQueryItem(name: "post_id", value: "eq.\(id)")])
        }
    }

    public func saved() async throws -> [SocialPost] {
        await withRepostCounts(try await rpc("social_saved", as: PostRow.self).map(\.post))
    }

    // MARK: Bluesky (issue 303)

    public func blueskyActivity(_ list: BlueskyActivity.List, owner: UUID) async throws -> [BlueskyActivity.Row] {
        var rows: [BlueskyActivity.Row] = []
        let pageSize = 500
        while true {
            let data = try await request(list.table, method: "GET", query: [
                URLQueryItem(name: "select", value: "digest,ciphertext"),
                URLQueryItem(name: "owner_id", value: "eq.\(owner.uuidString)"),
                URLQueryItem(name: "order", value: "created_at.desc,id.desc"),
                URLQueryItem(name: "limit", value: String(pageSize)),
                URLQueryItem(name: "offset", value: String(rows.count)),
            ])
            let page = try JSONDecoder().decode([BlueskyActivity.Row].self, from: data)
            rows.append(contentsOf: page)
            if page.count < pageSize { return rows }
        }
    }

    public func addBlueskyActivity(_ row: BlueskyActivity.Row, to list: BlueskyActivity.List, owner: UUID) async throws {
        do {
            _ = try await request(list.table, body: [
                "owner_id": owner.uuidString, "digest": row.digest.uuidString, "ciphertext": row.ciphertext,
            ])
        } catch SocialError.refused("Already done.") {}
    }

    public func removeBlueskyActivity(_ digest: UUID, from list: BlueskyActivity.List, owner: UUID) async throws {
        _ = try await request(list.table, method: "DELETE", query: [
            URLQueryItem(name: "owner_id", value: "eq.\(owner.uuidString)"),
            URLQueryItem(name: "digest", value: "eq.\(digest.uuidString)"),
        ])
    }

    // MARK: Reposts

    struct RepostRow: Decodable {
        let reposter_handle: String
        let reposter_name: String?
        let reposted_at: String
        let post: PostRow

        var entry: SocialPost? {
            guard let when = RestSocialServer.date(reposted_at) else { return nil }
            var entry = post.post
            entry.repostedBy = Reposter(handle: reposter_handle, name: reposter_name, date: when)
            return entry
        }
    }

    struct StatRow: Decodable {
        let post_id: UUID
        let reposts: Int
        let reposted: Bool
    }

    public func setReposted(_ reposted: Bool, post: UUID) async throws {
        let id = post.uuidString.lowercased()
        if reposted {
            do { _ = try await request("social_reposts", body: ["post_id": id]) } catch SocialError.refused("Already done.") {}
        } else {
            _ = try await request("social_reposts", method: "DELETE", query: [URLQueryItem(name: "post_id", value: "eq.\(id)")])
        }
    }

    /// Fills in each post's repost count and whether you reposted it. A failure leaves the counts at zero
    /// rather than losing the posts.
    func withRepostCounts(_ posts: [SocialPost]) async -> [SocialPost] {
        let ids = Set(posts.filter { $0.audience == .everyone }.map(\.id))
        guard !ids.isEmpty,
              let rows = try? await rpc("social_repost_stats", ["p_posts": ids.map { $0.uuidString.lowercased() }], as: StatRow.self)
        else { return posts }
        let stats = Dictionary(rows.map { ($0.post_id, $0) }, uniquingKeysWith: { a, _ in a })
        return posts.map { post in
            guard let row = stats[post.id] else { return post }
            var post = post
            post.reposts = row.reposts
            post.reposted = row.reposted
            return post
        }
    }

    /// Posts and reposts as one list, newest first. Where a post is both posted and reposted in the list, or
    /// reposted twice, it shows once: as posted, else by the latest repost. When either list came back full,
    /// the merge stops where that list did, so a later page can pick up from the oldest entry without a gap.
    static func merged(_ posts: [SocialPost], _ reposts: [SocialPost], pageSize: Int) -> [SocialPost] {
        var cutoff = Date.distantPast
        if posts.count >= pageSize, let oldest = posts.map(\.date).min() { cutoff = max(cutoff, oldest) }
        if reposts.count >= pageSize, let oldest = reposts.map(\.feedDate).min() { cutoff = max(cutoff, oldest) }
        var seen = Set(posts.map(\.id))
        var result = posts
        for entry in reposts.sorted(by: { $0.feedDate > $1.feedDate }) where seen.insert(entry.id).inserted { result.append(entry) }
        return result.filter { $0.feedDate >= cutoff }.sorted { $0.feedDate > $1.feedDate }
    }

    // MARK: Stories

    struct StoryRow: Decodable {
        let id: UUID
        let handle: String
        let display_name: String?
        let kind: String
        let body: String
        let background: String?
        let media: [PostMedia]?
        let created_at: String
        let viewed: Bool

        /// Nil for anything this version can't show or that breaks the limits.
        var story: SocialStory? {
            guard let kind = SocialStory.Kind(rawValue: kind), let date = RestSocialServer.date(created_at) else { return nil }
            let media = media ?? []
            guard StoryLimits.problem(kind: kind, text: body, media: media, encrypted: false) == nil else { return nil }
            return SocialStory(id: id, author: handle, authorName: display_name, audience: .everyone, kind: kind, text: body,
                               background: background.flatMap(StoryBackground.init(rawValue:)), media: media, date: date, viewed: viewed)
        }
    }

    public func stories() async throws -> [SocialStory] {
        try await rpc("social_stories", as: StoryRow.self).compactMap(\.story)
    }

    public func postStory(kind: SocialStory.Kind, text: String, background: StoryBackground?, media: [PostMedia]) async throws -> UUID {
        let items = try JSONSerialization.jsonObject(with: JSONEncoder().encode(media.map(\.forServer)))
        let data = try await request("social_stories", query: [URLQueryItem(name: "select", value: "id")], body: [
            "kind": kind.rawValue, "body": text, "background": background?.rawValue ?? NSNull(), "media": items,
        ], prefer: "return=representation")
        guard let row = try? JSONDecoder().decode([IDRow].self, from: data).first else {
            throw SocialError.failed("The story went up but its address didn't come back. Pull to refresh.")
        }
        return row.id
    }

    public func deleteStory(_ id: UUID) async throws {
        _ = try await request("social_stories", method: "DELETE", query: [URLQueryItem(name: "id", value: "eq.\(id.uuidString.lowercased())")])
    }

    public func viewStory(_ id: UUID, author: String) async throws {
        try await call("social_view_story", ["p_story": id.uuidString.lowercased(), "p_author": author])
    }

    public func storyViewers(_ id: UUID) async throws -> [String] {
        try await rpc("social_story_viewers", ["p_story": id.uuidString.lowercased()], as: HandleRow.self).map(\.handle)
    }
}

public extension SocialServer {
    func articleSubscription(_ handle: String, subscribe: Bool?) async throws -> Bool {
        throw SocialError.refused("Article subscriptions aren’t available on this server.")
    }

    func publishArticle(title: String, subtitle: String, body: String, tags: [String], media: [PostMedia], replacing: UUID?, group: UUID?) async throws -> UUID {
        throw SocialError.refused("Articles aren’t available on this server.")
    }

    func unpublishArticle(_ id: UUID) async throws {
        throw SocialError.refused("Articles aren’t available on this server.")
    }
}

extension SocialServer {
    public func posts(withIDs ids: [UUID]) async throws -> [SocialPost] { throw SocialError.refused("not available") }
}

public extension SocialServer {
    // Servers without stable request IDs still support review in the requests screen.
    func pendingRequest(_ username: String, id: UUID) async throws -> Bool { false }
    func declineRequest(_ username: String, id: UUID) async throws { throw SocialError.refused("Open follow requests to review this request.") }
}
