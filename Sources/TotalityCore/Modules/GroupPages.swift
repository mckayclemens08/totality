import CryptoKit
import Foundation

/// The group an article is published as (docs/group-articles-design.md). The page's ID is the server's and random;
/// it isn't the group's room.
public struct ArticleGroup: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let page: UUID
    public let name: String
    public var id: UUID { page }

    public init(page: UUID, name: String) {
        self.page = page
        self.name = name
    }
}

/// One group in the "Publish as" list. Groups makes these and the app hands them to the Reader.
public struct ArticleGroupChoice: Sendable, Equatable, Identifiable {
    /// The group's room, which stays on this phone.
    public let id: String
    public let name: String
    /// Your role, or why you can't publish as it now.
    public let detail: String
    /// Nil when you can't publish as it now.
    public let group: ArticleGroup?

    public init(id: String, name: String, detail: String, group: ArticleGroup?) {
        self.id = id
        self.name = name
        self.detail = detail
        self.group = group
    }
}

/// What the server has of an article you published, which the group's owner may have taken down since.
public struct ArticleStanding: Sendable, Equatable {
    public let isUp: Bool
    public let group: ArticleGroup?

    public init(isUp: Bool, group: ArticleGroup?) {
        self.isUp = isUp
        self.group = group
    }
}

/// Why an article wasn't published, where the screen has something of its own to offer.
public enum ArticleRefusal: LocalizedError, Equatable, Sendable {
    case offline
    /// The group's page doesn't let you publish now.
    case notAPublisher
    case privateAccount
    case takenDown

    public var errorDescription: String? {
        switch self {
        case .offline: "No connection."
        case .notAPublisher: "The owner changed who can."
        case .privateAccount: "Your account is private, so not everyone could read it. Make it public in Social to publish as a group."
        case .takenDown: "This article was taken down. Your draft is here."
        }
    }
}

/// Which page is a group's, as the group's owner said in its encrypted room. Anyone can learn a page's ID, so the ID
/// alone proves nothing: the page's owner also gave the server a keyed hash of the room, and a group that only names
/// somebody else's page can't come up with a key that fits its own room. The server never sees the key or the room.
public struct GroupPageRef: Codable, Sendable, Equatable, Hashable {
    public let page: UUID
    public let key: Data

    public init(page: UUID, key: Data = GroupPageRef.newKey()) {
        self.page = page
        self.key = key
    }

    public static func newKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    public var isValid: Bool { key.count == 32 }

    public func binding(to room: String) -> String { Self.binding(key: key, to: room) }

    /// What the server keeps for the page's owner.
    public static func binding(key: Data, to room: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(("totality.group-page.v1\n" + room).utf8), using: SymmetricKey(data: key))
            .map { String(format: "%02x", $0) }.joined()
    }
}

/// A group's page as this account may know it. Who else may publish is only for its owner (`publishers`).
public struct GroupPageStatus: Sendable, Equatable {
    public let id: UUID
    public let name: String
    public let isOwner: Bool
    public let mayPublish: Bool
    /// Who the owner said may take it over. Only the owner sees this.
    public let nextOwner: String?
    public let isOfferedToMe: Bool
    /// Which group it belongs to, as its owner told the server (`GroupPageRef`).
    public let binding: String
    /// The group's new room, for its owner and the person it's offered to.
    public let offeredBinding: String?
    /// False for a page that only lists a public group.
    public var articlesOn = true

    public init(id: UUID, name: String, isOwner: Bool, mayPublish: Bool, nextOwner: String? = nil, isOfferedToMe: Bool = false,
                binding: String, offeredBinding: String? = nil) {
        self.id = id
        self.name = name
        self.isOwner = isOwner
        self.mayPublish = mayPublish
        self.nextOwner = nextOwner
        self.isOfferedToMe = isOfferedToMe
        self.binding = binding
        self.offeredBinding = offeredBinding
    }
}

public struct GroupPageArticle: Sendable, Equatable, Identifiable {
    /// What someone who may read it sees.
    public struct Details: Sendable, Equatable {
        public let title: String
        public let handle: String
        public let publishedAt: Date
    }

    public let id: UUID
    /// Nil for one whose writer is private or blocked, or blocks this person. It can still be taken down.
    public let details: Details?

    public init(id: UUID, title: String, handle: String, publishedAt: Date) {
        self.id = id
        details = Details(title: title, handle: handle, publishedAt: publishedAt)
    }

    /// One this person may take down but not read.
    public init(hidden id: UUID) {
        self.id = id
        details = nil
    }

    public var url: URL? { details.flatMap { ArticleLink.url(handle: $0.handle, title: $0.title, id: id) } }
}

/// Where the website shows a public article.
public enum ArticleLink {
    public static func url(handle: String, title: String, id: UUID) -> URL? {
        guard handle.wholeMatch(of: /[a-zA-Z0-9_]{1,40}/) != nil else { return nil }
        let words = title.lowercased().split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }
        let slug = words.prefix(8).joined(separator: "-")
        let suffix = id.uuidString.lowercased()
        return URL(string: "https://app.usetotality.com/@\(handle)/\(slug.isEmpty ? suffix : slug + "-" + suffix)")
    }
}

public enum GroupPageError: LocalizedError, Equatable, Sendable {
    case signedOut, offline, notAllowed, noSuchPerson, tooMany, unavailable, failed

    public var errorDescription: String? {
        switch self {
        case .signedOut: "Sign in again, then try again."
        case .offline: "You’re offline. Try again when you’re connected."
        case .notAllowed: "Only the group’s owner can change this."
        case .noSuchPerson: "That person can’t be added."
        case .tooMany: "That’s as many as there can be."
        case .unavailable: "Articles from a group aren’t available on this server yet."
        case .failed: "Something went wrong. Try again."
        }
    }
}

/// Groups' public pages on Totality's server, which decides who may publish and checks it on every article. None of
/// it is encrypted: the group's name, its owner, who may publish and the articles.
public protocol GroupPageService: Sendable {
    /// `binding` says which group it's for (`GroupPageRef.binding`).
    func create(name: String, binding: String) async throws -> UUID
    func rename(_ page: UUID, to name: String) async throws
    func setPublisher(_ handle: String, _ may: Bool, on page: UUID) async throws
    func publishers(of page: UUID) async throws -> [String]
    /// The pages that exist. One that's missing was turned off, or its owner left Totality.
    func status(of pages: [UUID]) async throws -> [UUID: GroupPageStatus]
    func articles(of page: UUID) async throws -> [GroupPageArticle]
    func takeDown(_ article: UUID, from page: UUID) async throws
    /// Takes every article down and forgets the page. Safe to repeat.
    func turnOff(_ page: UUID) async throws
    /// Lets someone take the page over, for the group's new room. They can do it at once, so this is only for a group
    /// whose handover is finished.
    func offer(_ page: UUID, to handle: String, binding: String) async throws
    /// Takes the offer only while it's the one with this binding. Safe to repeat.
    func accept(_ page: UUID, binding: String) async throws
    /// Before a group is deleted: takes down everything under its page, and the page too if it's yours. True only when
    /// the server says nothing is left. It checks who may, and the binding, in the same step.
    func close(_ page: UUID, binding: String) async throws -> Bool
    /// Your own article, or nil if the server has none of yours with that ID.
    func standing(of article: UUID) async throws -> ArticleStanding?
}

public enum GroupPageName {
    /// A group's name within the server's rules: one line of 1 to 80 characters.
    public static func clean(_ name: String) -> String {
        var line = ""
        for scalar in name.unicodeScalars {
            // Marks that turn text around could make the name read as something else.
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) { continue }
            line.unicodeScalars.append(scalar.properties.generalCategory == .control ? " " : scalar)
        }
        var out = ""
        for scalar in line.split(whereSeparator: \.isWhitespace).joined(separator: " ").unicodeScalars.prefix(80) {
            out.unicodeScalars.append(scalar)
        }
        out = out.trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? "Group" : out
    }
}

/// The pages on Totality's Supabase, with the signed-in person's own token.
public final class RestGroupPages: GroupPageService {
    private let base: URL
    private let key: String
    private let token: @Sendable () async throws -> String
    private let session: URLSession

    public init(base: URL, publishableKey: String, token: @escaping @Sendable () async throws -> String, session: URLSession = .shared) {
        self.base = base
        self.key = publishableKey
        self.token = token
        self.session = session
    }

    private struct StatusRow: Decodable {
        let id: UUID, name: String, is_owner: Bool, may_publish: Bool, next_owner: String?, offered_to_me: Bool
        let binding: String, offered_binding: String?
    }
    private struct PersonRow: Decodable { let handle: String }
    private struct ArticleRow: Decodable { let id: UUID, title: String?, handle: String?, published_at: String? }
    private struct StandingRow: Decodable { let article_unpublished_at: String?, group_page_id: UUID? }

    public func create(name: String, binding: String) async throws -> UUID {
        try decode(UUID.self, try await call("group_page_create", ["p_name": GroupPageName.clean(name), "p_binding": binding]))
    }

    public func rename(_ page: UUID, to name: String) async throws {
        _ = try await call("group_page_rename", ["p_page": Self.text(page), "p_name": GroupPageName.clean(name)])
    }

    public func setPublisher(_ handle: String, _ may: Bool, on page: UUID) async throws {
        _ = try await call("group_page_set_publisher", ["p_page": Self.text(page), "p_handle": handle.lowercased(), "p_may": may])
    }

    public func publishers(of page: UUID) async throws -> [String] {
        try decode([PersonRow].self, try await call("group_page_people", ["p_page": Self.text(page)])).map(\.handle)
    }

    public func status(of pages: [UUID]) async throws -> [UUID: GroupPageStatus] {
        guard !pages.isEmpty else { return [:] }
        let rows = try decode([StatusRow].self, try await call("group_page_status", ["p_pages": pages.map(Self.text)]))
        var found = Dictionary(rows.map {
            ($0.id, GroupPageStatus(id: $0.id, name: $0.name, isOwner: $0.is_owner, mayPublish: $0.may_publish,
                                    nextOwner: $0.next_owner, isOfferedToMe: $0.offered_to_me,
                                    binding: $0.binding, offeredBinding: $0.offered_binding))
        }) { first, _ in first }
        do {
            for flags in try await listingRows(Array(found.keys)) { found[flags.id]?.articlesOn = flags.articles }
        } catch GroupPageError.unavailable {
            // A server from before public groups: every page is an articles page.
        }
        return found
    }

    public func articles(of page: UUID) async throws -> [GroupPageArticle] {
        try Self.articles(from: try await call("group_page_articles", ["p_page": Self.text(page)]))
    }

    static func articles(from data: Data) throws -> [GroupPageArticle] {
        guard let rows = try? JSONDecoder().decode([ArticleRow].self, from: data) else { throw GroupPageError.failed }
        return rows.map { row in
            guard let title = row.title, let handle = row.handle, let date = row.published_at.flatMap(Self.date) else {
                return GroupPageArticle(hidden: row.id)
            }
            return GroupPageArticle(id: row.id, title: title, handle: handle, publishedAt: date)
        }
    }

    public func takeDown(_ article: UUID, from page: UUID) async throws {
        _ = try await call("group_page_take_down", ["p_page": Self.text(page), "p_article": Self.text(article)])
    }

    public func turnOff(_ page: UUID) async throws {
        _ = try await call("group_page_turn_off", ["p_page": Self.text(page)])
    }

    public func offer(_ page: UUID, to handle: String, binding: String) async throws {
        _ = try await call("group_page_offer", ["p_page": Self.text(page), "p_handle": handle.lowercased(), "p_binding": binding])
    }

    public func accept(_ page: UUID, binding: String) async throws {
        _ = try await call("group_page_accept", ["p_page": Self.text(page), "p_binding": binding])
    }

    public func close(_ page: UUID, binding: String) async throws -> Bool {
        try decode(Bool.self, try await call("group_page_close", ["p_page": Self.text(page), "p_binding": binding]))
    }

    public func standing(of article: UUID) async throws -> ArticleStanding? {
        let data = try await send("rest/v1/social_posts?id=eq.\(Self.text(article))&select=article_unpublished_at,group_page_id", method: "GET")
        guard let row = try decode([StandingRow].self, data).first else { return nil }
        var group: ArticleGroup?
        if let page = row.group_page_id, let status = try await status(of: [page])[page] {
            group = ArticleGroup(page: page, name: status.name)
        }
        return ArticleStanding(isUp: row.article_unpublished_at == nil, group: group)
    }

    static func text(_ id: UUID) -> String { id.uuidString.lowercased() }

    private static func date(_ text: String) -> Date? {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw GroupPageError.failed }
    }

    func call(_ name: String, _ body: [String: Any]) async throws -> Data {
        try await send("rest/v1/rpc/" + name, method: "POST", body: body)
    }

    private func send(_ path: String, method: String, body: [String: Any]? = nil) async throws -> Data {
        guard let url = URL(string: path, relativeTo: base) else { throw GroupPageError.failed }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        let token: String
        do { token = try await self.token() } catch { throw GroupPageError.signedOut }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            // A screen that closed isn't a phone without a connection.
            if error.code == .cancelled { throw CancellationError() }
            throw GroupPageError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.error(status: status, data: data) }
        return data
    }

    /// The server's refusal, matched but never shown.
    static func error(status: Int, data: Data) -> GroupPageError {
        let answer = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = answer["code"] as? String ?? ""
        let message = answer["message"] as? String ?? ""
        if status == 401 { return .signedOut }
        // A server from before this feature has neither the functions nor the column.
        if code == "PGRST202" || code == "42703" { return .unavailable }
        if message.contains("no such person") { return .noSuchPerson }
        if message.contains("too many") { return .tooMany }
        if status == 403 || code == "42501" { return .notAllowed }
        return .failed
    }
}
