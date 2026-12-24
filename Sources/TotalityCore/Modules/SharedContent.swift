import Foundation

/// How one module's content travels inside a chat message, and what the chat shows for it. Messages and
/// Social never import each other: Social hands the app a `ShareRequest`, Messages sends `SharedContentLink`
/// text inside an end-to-end encrypted message, and the recipient's device asks the owning module what to show.
public enum SharedContentLink {
    private static let prefix = "totality://share/"

    /// The message text for a shared item. It holds only the module, kind and id, plus the author's handle so
    /// a placeholder can name whose post it is. Never a title, text, image or caption.
    public static func text(for ref: ContentRef, author: String? = nil) -> String {
        var text = "\(prefix)\(ref.module.rawValue)/\(ref.kind.rawValue)/\(ref.id.uuidString.lowercased())"
        if let author = author?.lowercased(), isHandle(author) { text += "?by=\(author)" }
        return text
    }

    /// What a message body is, if it is exactly one shared-item link. Anything else stays an ordinary message.
    public static func parse(_ body: String) -> Shared? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let roomLink = SharedRoomLink.parse(trimmed) {
            return Shared(ref: roomLink.ref, author: nil, roomLink: roomLink)
        }
        guard trimmed.hasPrefix(prefix), !trimmed.contains(where: \.isWhitespace) else { return nil }
        let rest = trimmed.dropFirst(prefix.count)
        let halves = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let parts = halves[0].split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let module = ModuleID(rawValue: String(parts[0])),
              let kind = ContentKind(rawValue: String(parts[1])),
              let id = UUID(uuidString: String(parts[2])) else { return nil }
        var author: String?
        if halves.count == 2 {
            for pair in halves[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2, kv[0] == "by", isHandle(String(kv[1])) { author = String(kv[1]) }
            }
        }
        let ref = ContentRef(module: module, kind: kind, id: id, keyRef: .plain, preview: .init(title: "Shared \(kind.rawValue)"))
        return Shared(ref: ref, author: author)
    }

    /// The chat list's one line for a shared item, in place of the link.
    public static func summary(of body: String) -> String? {
        guard let shared = parse(body) else { return nil }
        if let link = shared.roomLink { return "Shared a \(link.kind.noun)" }
        return shared.ref.kind == .post ? "Shared a post" : "Shared an item"
    }

    private static func isHandle(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 40 && text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" }
    }

    public struct Shared: Hashable, Sendable {
        public let ref: ContentRef
        /// The author's handle, when the sender's phone included it.
        public let author: String?
        public let roomLink: SharedRoomLink?

        public init(ref: ContentRef, author: String?, roomLink: SharedRoomLink? = nil) {
            self.ref = ref
            self.author = author
            self.roomLink = roomLink
        }
    }
}

/// A chat can point at a doc or a list that already has its own encrypted room. The message contains
/// the two IDs and the type. It carries no content, key, invitation, or authority to join.
public struct SharedRoomLink: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case doc, list

        public var module: ModuleID { self == .doc ? .reader : .tasks }
        public var noun: String { self == .doc ? "doc" : "list" }
        public var cardLabel: String { self == .doc ? "Shared doc · Reader" : "Shared list · Tasks" }
    }

    public let kind: Kind
    public let room: String
    public let item: UUID

    public init?(kind: Kind, room: String, item: UUID) {
        guard room.hasPrefix("!"), (2...255).contains(room.utf8.count),
              room.dropFirst().utf8.allSatisfy({ (0x21...0x7E).contains($0) && ![35, 37, 47, 63].contains($0) }) else { return nil }
        self.kind = kind
        self.room = room
        self.item = item
    }

    var ref: ContentRef {
        ContentRef(module: kind.module, kind: kind == .doc ? .doc : .taskList, id: item, keyRef: .plain, preview: .init(title: "Shared \(kind.noun)"))
    }

    public var messageText: String {
        var link = URLComponents()
        link.scheme = "totality"
        link.host = "room"
        link.path = "/\(kind.rawValue)/\(item.uuidString.lowercased())"
        link.queryItems = [URLQueryItem(name: "id", value: room)]
        return link.string ?? ""
    }

    static func parse(_ text: String) -> SharedRoomLink? {
        guard text.hasPrefix("totality://room/"), let parts = URLComponents(string: text),
              parts.host == "room", parts.fragment == nil, let query = parts.queryItems, query.count == 1,
              query[0].name == "id", let room = query[0].value else { return nil }
        let path = parts.path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 3, path[0].isEmpty, let kind = Kind(rawValue: String(path[1])),
              let item = UUID(uuidString: String(path[2])),
              let link = SharedRoomLink(kind: kind, room: room, item: item), link.messageText == text else { return nil }
        return link
    }
}

/// What the person pressed Share on, handed by the module to the app and on to Messages' picker.
public struct ShareRequest: Identifiable, Equatable, Sendable {
    public let ref: ContentRef
    public let author: String
    public let authorName: String
    /// The start of the post, for the picker's preview row on the sender's phone. It is never sent.
    public let snippet: String
    /// A web link, for public items only. Nil means Copy link is off, and why is `linkReason`.
    public let link: URL?
    public let linkReason: String?
    /// Sent as the message itself instead of a link, for something private that only the sender can open,
    /// like a workout summary from Health (issue 304). The person sees it before pressing Send.
    public let text: String?
    /// Context under the exact payload, when the source provides a reviewed share.
    public let disclosure: String?
    public let roomLink: SharedRoomLink?
    /// Something from the Reader, sent as the file itself.
    public let file: ReaderAttachment?

    public var id: UUID { ref.id }

    public init(ref: ContentRef, author: String, authorName: String, snippet: String, link: URL?, linkReason: String?, text: String? = nil,
                disclosure: String? = nil, roomLink: SharedRoomLink? = nil, file: ReaderAttachment? = nil) {
        self.file = file
        self.ref = ref
        self.author = author
        self.authorName = authorName
        self.snippet = snippet
        self.link = link
        self.linkReason = linkReason
        self.text = text
        self.disclosure = disclosure
        self.roomLink = roomLink
    }

    public init(roomLink: SharedRoomLink, title: String) {
        let ref = ContentRef(
            module: roomLink.ref.module, kind: roomLink.ref.kind, id: roomLink.item,
            keyRef: .plain, preview: .init(title: title)
        )
        self.init(
            ref: ref, author: "", authorName: "", snippet: "", link: nil, linkReason: nil,
            disclosure: "Only people who already have access can open this \(roomLink.kind.noun).",
            roomLink: roomLink
        )
    }

    /// A whole file from the Reader.
    public init(file: ReaderAttachment) {
        self.init(ref: file.ref, author: "", authorName: "", snippet: "", link: nil, linkReason: nil,
                  disclosure: "They get their own copy of this file, end-to-end encrypted.", file: file)
    }

    /// A reviewed standalone message. The source reference is only for the local picker.
    public init(module: ModuleID, kind: ContentKind, title: String, summary: String? = nil, publicLink: URL? = nil, disclosure: String) {
        let link = publicLink.flatMap(Self.shareableWebLink)
        let ref = ContentRef(module: module, kind: kind, id: UUID(), keyRef: .plain, preview: .init(title: title))
        let text = [title, summary, link?.absoluteString].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        self.init(ref: ref, author: "", authorName: "", snippet: "", link: link, linkReason: nil, text: text, disclosure: disclosure)
    }

    public static func shareableWebLink(_ url: URL) -> URL? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host?.lowercased(), !host.contains(":"),
              let suffix = host.split(separator: ".").last, host.contains("."), suffix.contains(where: \.isLetter),
              !["local", "localhost", "internal", "lan", "home", "onion"].contains(String(suffix)),
              parts.user == nil, parts.password == nil else { return nil }
        return url
    }

    /// The note Messages sends alongside a shared item, after trimming.
    public static func sentNote(_ note: String) -> String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The text that goes in the message.
    public var messageText: String {
        roomLink?.messageText ?? text ?? SharedContentLink.text(for: ref, author: author)
    }
}

/// The account and content lifetime during which a selection can be used.
public struct ContentSession: Equatable, Sendable {
    public let owner: String
    public let revision: UUID

    public init(owner: String, revision: UUID) {
        self.owner = owner
        self.revision = revision
    }
}

/// A single share sheet belongs to the screen and content session that received the Share tap.
public struct PendingChatShare: Identifiable, Sendable {
    public let id = UUID()
    public let request: ShareRequest
    public let session: ContentSession
    public let presenter: ModuleID?

    public init(request: ShareRequest, session: ContentSession, presenter: ModuleID?) {
        self.request = request
        self.session = session
        self.presenter = presenter
    }

    public func canPresent(session: ContentSession?, presenter: ModuleID?) -> Bool {
        self.session == session && self.presenter == presenter
    }
}

public enum ShareLimits {
    /// Most chats one send can reach, to keep it from being used to spam.
    public static let maxTargets = 10

    /// The chats a send reaches: no repeats, and no more than the limit. Extra ones are dropped, never sent.
    public static func limited(_ targets: [String]) -> [String] {
        var seen = Set<String>()
        return Array(targets.filter { seen.insert($0).inserted }.prefix(maxTargets))
    }

    /// Send is on only with someone picked and within the limit.
    public static func canSend(selected: Int) -> Bool { selected > 0 && selected <= maxTargets }
}

/// What a shared item shows as, decided on the recipient's own device with the recipient's own access.
public enum SharedCardState: Equatable, Sendable {
    case card(SharedCardContent)
    case live(SharedRoomCard)
    /// This person can't open it: it may be limited to its author's friends or approved followers, or be gone.
    case unavailable(author: String?)
    /// It didn't load. Trying again may work.
    case failed
}

public struct SharedRoomCard: Equatable, Sendable {
    public let title: String
    public let excerpt: String?
    public let status: String

    public init(title: String, excerpt: String? = nil, status: String) {
        self.title = title
        self.excerpt = excerpt
        self.status = status
    }
}

public struct SharedCardContent: Equatable, Sendable {
    public let authorName: String
    public let author: String
    public let audience: String
    public let text: String
    public let thumbnail: Data?
    public let likes: Int?
    public let comments: Int

    public init(authorName: String, author: String, audience: String, text: String, thumbnail: Data?, likes: Int?, comments: Int) {
        self.authorName = authorName
        self.author = author
        self.audience = audience
        self.text = text
        self.thumbnail = thumbnail
        self.likes = likes
        self.comments = comments
    }
}

/// How the app lets Messages draw and open a shared item without Messages knowing which module owns it.
public struct SharedContentHooks: Sendable {
    public let resolve: @Sendable @MainActor (ContentRef, _ author: String?) async -> SharedCardState
    /// Changes when a rendered card needs to discard its preview and recheck access.
    /// Read while the card draws, so it must come from observable objects, never another view's state.
    public let revision: @Sendable @MainActor () -> [UUID]
    /// Changes when a card on screen should look for something newer, keeping what it shows meanwhile.
    public let beat: @Sendable @MainActor () -> UUID?
    /// Opens the item in its own module, or returns the current placeholder if access could not be confirmed.
    public let open: @Sendable @MainActor (ContentRef, _ author: String?) async -> SharedCardState?
    /// Opens a person's profile, for a placeholder's View profile.
    public let openAuthor: @Sendable @MainActor (String) -> Void
    public let resolveRoom: @Sendable @MainActor (SharedRoomLink) async -> SharedCardState
    public let openRoom: @Sendable @MainActor (SharedRoomLink) async -> SharedCardState?

    public init(
        resolve: @escaping @Sendable @MainActor (ContentRef, _ author: String?) async -> SharedCardState,
        revision: @escaping @Sendable @MainActor () -> [UUID],
        beat: @escaping @Sendable @MainActor () -> UUID? = { nil },
        open: @escaping @Sendable @MainActor (ContentRef, _ author: String?) async -> SharedCardState?,
        openAuthor: @escaping @Sendable @MainActor (String) -> Void,
        resolveRoom: @escaping @Sendable @MainActor (SharedRoomLink) async -> SharedCardState = { _ in .unavailable(author: nil) },
        openRoom: @escaping @Sendable @MainActor (SharedRoomLink) async -> SharedCardState? = { _ in .unavailable(author: nil) }
    ) {
        self.resolve = resolve
        self.revision = revision
        self.beat = beat
        self.open = open
        self.openAuthor = openAuthor
        self.resolveRoom = resolveRoom
        self.openRoom = openRoom
    }
}
