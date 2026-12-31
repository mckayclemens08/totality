import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// What a public group shows of itself beyond its name. None of it is encrypted.
public struct GroupListing: Sendable, Equatable {
    public var description: String
    public var picture: Data?
    public var memberCount: Int?
    public var inviteLink: String?

    public init(description: String = "", picture: Data? = nil, memberCount: Int? = nil, inviteLink: String? = nil) {
        self.description = description
        self.picture = picture
        self.memberCount = memberCount
        self.inviteLink = inviteLink
    }
}

/// A public group as someone outside it sees it.
public struct PublicGroupCard: Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public let name: String
    public let description: String
    public let picture: Data?
    /// Nil when the server's count is too old to trust.
    public let memberCount: Int?
    public let inviteLink: URL?

    public init(id: UUID, name: String, description: String, picture: Data?, memberCount: Int?, inviteLink: URL?) {
        self.id = id
        self.name = name
        self.description = description
        self.picture = picture
        self.memberCount = memberCount
        self.inviteLink = inviteLink
    }

    public var members: String? { memberCount.map { "\($0) \($0 == 1 ? "member" : "members")" } }
}

/// What to do with a part of a listing that only a person changes.
public enum ListingChange<Value: Sendable & Equatable>: Sendable, Equatable {
    case keep
    case set(Value?)
}

/// The listing kept beside a group's page. Its owner and the people who may publish change it.
public protocol GroupListingService: GroupPageService {
    /// A page for a listing alone, not yet findable.
    func listingPage(name: String, binding: String) async throws -> UUID
    func turnOnArticles(_ page: UUID) async throws
    /// Keeps the listing. `turnOff` deletes the page and its listing.
    func turnOffArticles(_ page: UUID) async throws
    /// Nil when it isn't listed. Also how to learn whether the server has public groups at all.
    func listing(of page: UUID?) async throws -> GroupListing?
    /// `updateOnly` brings a listing that's there up to date and never makes one.
    func setListing(_ page: UUID, binding: String, description: String, memberCount: Int?,
                    picture: ListingChange<Data>, link: ListingChange<String>, updateOnly: Bool) async throws
    /// Safe to repeat.
    func removeListing(_ page: UUID) async throws
}

/// Public groups, for anyone signed in.
public struct BlockedPublicGroup: Decodable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

public extension PublicGroupDirectory {
    func blockedPublicGroups() async throws -> [BlockedPublicGroup] { [] }
    func unblockPublicGroup(_ id: UUID) async throws { throw GroupPageError.unavailable }
}

public protocol PublicGroupDirectory: Sendable {
    func searchPublicGroups(_ query: String) async throws -> [PublicGroupCard]
    func blockPublicGroup(_ id: UUID) async throws
    /// The ones this account blocked that are still listed.
    func blockedPublicGroups() async throws -> [BlockedPublicGroup]
    func unblockPublicGroup(_ id: UUID) async throws
    func reportPublicGroup(_ id: UUID, reason: String) async throws
}

/// Where Search and Find people send someone who wants a public group.
@MainActor @Observable
public final class PublicGroupsRouter {
    public enum Shown: Identifiable, Equatable {
        case search(String)
        case group(PublicGroupCard)

        public var id: String {
            switch self {
            case .search(let query): "search:" + query
            case .group(let card): card.id.uuidString
            }
        }
    }

    public static let shared = PublicGroupsRouter()
    public var shown: Shown?
    @ObservationIgnored public var directory: (any PublicGroupDirectory)? {
        didSet { answered = false }
    }
    @ObservationIgnored private var answered = false

    /// Whether the server has public groups. It's asked with no words.
    public func isAvailable() async -> Bool {
        if !answered, let directory, (try? await directory.searchPublicGroups("")) != nil { answered = true }
        return answered
    }

    /// After the screen that asked has gone, so two sheets don't meet.
    public func showSearch(_ query: String) {
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            shown = .search(query)
        }
    }
}

/// The row in Search that leads to public groups. What's typed into Search stays on the phone until this row is
/// tapped.
public struct PublicGroupsSearcher: ModuleSearcher {
    private static let prefix = "public-groups:"
    public let module = ModuleID.groups
    public let kinds: Set<ContentKind> = []

    public init() {}

    public func search(_ query: String) async throws -> [SearchHit] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard wanted.count >= 3, await PublicGroupsRouter.shared.isAvailable() else { return [] }
        return [SearchHit(module: .groups, itemID: Self.prefix + wanted, title: "Search public groups for “\(wanted)”")]
    }

    public static func query(from itemID: String) -> String? {
        itemID.hasPrefix(prefix) ? String(itemID.dropFirst(prefix.count)) : nil
    }
}

/// The small copy of a picture that goes on a public listing: rebuilt from pixels, so no place, date or camera
/// comes with it.
public enum PublicPicture {
    public static let side = 512
    public static let maximumBytes = 100_000

    public static func stripped(_ data: Data) -> Data? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: small.width, height: small.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        canvas.draw(small, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
        guard let fresh = canvas.makeImage() else { return nil }
        for quality in [0.8, 0.6, 0.4, 0.2] {
            let out = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(writer, fresh, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { return nil }
            if out.length <= maximumBytes { return out as Data }
        }
        return nil
    }
}

private struct ListingRow: Decodable {
    let listed: Bool, description: String?, picture: String?, member_count: Int?, invite_link: String?
}
struct ListingFlags: Decodable { let id: UUID, articles: Bool }
private struct CardRow: Decodable {
    let id: UUID, name: String, description: String, picture: String?, member_count: Int?, invite_link: String?
}

private func bytes(_ text: String?) -> Data? {
    text.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
}

extension RestGroupPages: GroupListingService, PublicGroupDirectory {
    public func blockedPublicGroups() async throws -> [BlockedPublicGroup] {
        try decode([BlockedPublicGroup].self, try await call("group_listing_blocked", [:]))
    }

    public func unblockPublicGroup(_ id: UUID) async throws {
        _ = try await call("group_listing_unblock", ["p_page": Self.text(id)])
    }

    func listingRows(_ pages: [UUID]) async throws -> [ListingFlags] {
        try decode([ListingFlags].self, try await call("group_listing_status", ["p_pages": pages.map(Self.text)]))
    }

    public func listingPage(name: String, binding: String) async throws -> UUID {
        try decode(UUID.self, try await call("group_listing_page", ["p_name": GroupPageName.clean(name), "p_binding": binding]))
    }

    public func turnOnArticles(_ page: UUID) async throws {
        _ = try await call("group_page_articles_on", ["p_page": Self.text(page)])
    }

    public func turnOffArticles(_ page: UUID) async throws {
        _ = try await call("group_page_articles_off", ["p_page": Self.text(page)])
    }

    public func listing(of page: UUID?) async throws -> GroupListing? {
        let pages = page.map { [Self.text($0)] } ?? []
        let rows = try decode([ListingRow].self, try await call("group_listing_status", ["p_pages": pages]))
        guard let row = rows.first, row.listed else { return nil }
        return GroupListing(description: row.description ?? "", picture: bytes(row.picture),
                            memberCount: row.member_count, inviteLink: row.invite_link)
    }

    public func setListing(_ page: UUID, binding: String, description: String, memberCount: Int?,
                           picture: ListingChange<Data>, link: ListingChange<String>, updateOnly: Bool) async throws {
        var body: [String: Any] = [
            "p_page": Self.text(page), "p_binding": binding, "p_description": String(description.unicodeScalars.prefix(500)),
            "p_count": memberCount as Any? ?? NSNull(), "p_update_only": updateOnly,
        ]
        if case .set(let data) = picture {
            body["p_keep_picture"] = false
            body["p_picture"] = data?.base64EncodedString() as Any? ?? NSNull()
        }
        if case .set(let text) = link {
            body["p_keep_link"] = false
            body["p_link"] = text as Any? ?? NSNull()
        }
        _ = try await call("group_listing_set", body)
    }

    public func removeListing(_ page: UUID) async throws {
        _ = try await call("group_listing_remove", ["p_page": Self.text(page)])
    }

    public func searchPublicGroups(_ query: String) async throws -> [PublicGroupCard] {
        try decode([CardRow].self, try await call("group_listing_search", ["p_query": query])).map {
            PublicGroupCard(id: $0.id, name: $0.name, description: $0.description, picture: bytes($0.picture),
                            memberCount: $0.member_count, inviteLink: $0.invite_link.flatMap(URL.init(string:)))
        }
    }

    public func blockPublicGroup(_ id: UUID) async throws {
        _ = try await call("group_listing_block", ["p_page": Self.text(id)])
    }

    public func reportPublicGroup(_ id: UUID, reason: String) async throws {
        _ = try await call("group_listing_report", ["p_page": Self.text(id), "p_reason": reason])
    }
}
