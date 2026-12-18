import Foundation

/// Synced blocks (step 6 mockup, Databases screens 17–21). A block lives in its own group doc, the
/// source, so it has its own audience: putting it in a doc gives no one access to that doc, and seeing
/// it needs access to the source. A doc holds only a reference block naming the source's room.
public enum SyncedBlockText {
    /// The fence a reference block is written in.
    public static let referenceLanguage = "totality-synced"
    /// The source doc's first block, marking it as a synced block rather than a document.
    public static let sourceLanguage = "totality-synced-source"
    public static let deletedMark = "deleted"
    public static let nameLimit = 80
    public static let textLimit = 4_000

    public static func reference(room: String) -> String {
        "```\(referenceLanguage)\n\(room)\n```"
    }

    /// The source room a reference block names, or nil for any other block.
    public static func referencedRoom(_ text: String) -> String? {
        guard let inner = fenced(text, language: referenceLanguage) else { return nil }
        let room = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard room.hasPrefix("!"), room.count <= 255, !room.contains(where: \.isWhitespace) else { return nil }
        return room
    }

    public static func sourceMarker(deleted: Bool = false) -> String {
        "```\(sourceLanguage)\n\(deleted ? deletedMark : "")\n```"
    }

    /// Whether a block is a source marker, and if so whether the block was deleted everywhere.
    public static func sourceMark(_ text: String) -> (isSource: Bool, deleted: Bool) {
        guard let inner = fenced(text, language: sourceLanguage) else { return (false, false) }
        return (true, inner.trimmingCharacters(in: .whitespacesAndNewlines) == deletedMark)
    }

    /// Every source room a doc's text refers to.
    public static func referencedRooms(inBlocks blocks: [String]) -> [String] {
        var seen = Set<String>()
        return blocks.compactMap(referencedRoom).filter { seen.insert($0).inserted }
    }

    private static func fenced(_ text: String, language: String) -> String? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "```\(language)\n"
        guard normalized.hasPrefix(prefix), normalized.hasSuffix("```"), normalized.count >= prefix.count + 3 else { return nil }
        let inner = normalized.dropFirst(prefix.count).dropLast(3)
        guard !inner.contains("```") else { return nil }
        return String(inner)
    }
}

/// What a source doc holds, as its host reads it.
public struct SyncedBlockContent: Equatable, Sendable {
    public let name: String
    public let text: String
    public let deleted: Bool

    public init(name: String, text: String, deleted: Bool) {
        self.name = name
        self.text = text
        self.deleted = deleted
    }
}

/// One synced block as a doc shows it.
public struct SyncedBlockInfo: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        case ready
        /// You can't open the source: it was restricted, or you were removed.
        case unavailable
        /// Deleted everywhere; docs show nothing for it.
        case deleted
    }

    public let room: String
    public let name: String
    public let text: String
    public let state: State
    public let canEdit: Bool
    /// Titles of the docs it's in, and who can open each (such as "Studio North members").
    public let usedIn: [Use]
    public var id: String { room }

    public struct Use: Equatable, Sendable {
        public let room: String
        public let title: String
        public let audience: String

        public init(room: String, title: String, audience: String) {
            self.room = room
            self.title = title
            self.audience = audience
        }
    }

    public init(room: String, name: String, text: String, state: State, canEdit: Bool, usedIn: [Use]) {
        self.room = room
        self.name = name
        self.text = text
        self.state = state
        self.canEdit = canEdit
        self.usedIn = usedIn
    }

    public static func unavailable(_ room: String) -> SyncedBlockInfo {
        SyncedBlockInfo(room: room, name: "", text: "", state: .unavailable, canEdit: false, usedIn: [])
    }
}

/// What Groups lends a doc for synced blocks. Every call is scoped to the group the doc is in.
@MainActor
public protocol SyncedBlockProviding: AnyObject {
    /// Blocks in the doc's group you can open, for the picker.
    func syncedBlocks(near docRoom: String) async -> [SyncedBlockInfo]
    /// One block, as the doc at `docRoom` shows it. Reads only the source; `usedIn` is left empty.
    func syncedBlock(_ room: String, near docRoom: String) async -> SyncedBlockInfo
    /// The other docs in the group that use a block, for its detail screen.
    func syncedBlockUses(_ room: String, near docRoom: String) async -> [SyncedBlockInfo.Use]
    /// Makes a source for a new block and returns its room. Needs the right to create docs in the group.
    func makeSyncedBlock(name: String, text: String, near docRoom: String) async throws -> String
    /// Changes the block's text everywhere it's used. Needs edit access to the source.
    func editSyncedBlock(_ room: String, text: String, near docRoom: String) async throws
    /// Marks the block deleted, so every doc that uses it shows nothing. Plain copies stay.
    func deleteSyncedBlock(_ room: String, near docRoom: String) async throws
}

/// How a doc host reaches the provider: a lookup the app hands the host through `ModuleRegistry`.
public typealias SyncedBlockLookup = @MainActor @Sendable () -> (any SyncedBlockProviding)?
