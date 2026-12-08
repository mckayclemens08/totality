import Foundation

/// An opaque selection handed to Ask Totality. The owning module resolves it after access is allowed.
public struct AIAskContext: Identifiable, Hashable, Sendable {
    public let id: String
    public let module: ModuleID
    public let isItem: Bool
    public let allowsOneTimeRead: Bool
    public let isEphemeral: Bool

    public init(id: String, module: ModuleID, allowsOneTimeRead: Bool = true, isEphemeral: Bool = false) {
        self.id = id
        self.module = module
        isItem = true
        self.isEphemeral = isEphemeral
        self.allowsOneTimeRead = allowsOneTimeRead && !isEphemeral && module != .health && module != .calls
            && (module != .mail || MailMessageReference(itemID: id) != nil)
    }

    public init(module: ModuleID) {
        id = module.rawValue + ".home"
        self.module = module
        isItem = false
        allowsOneTimeRead = false
        isEphemeral = false
    }
}

/// The opaque Mail item ID for a single message. A bare UUID addresses a conversation instead.
public struct MailMessageReference: Hashable, Sendable {
    private static let prefix = "message:"
    public let id: UUID

    public init(id: UUID) { self.id = id }

    public init?(itemID: String) {
        guard itemID.hasPrefix(Self.prefix),
              let id = UUID(uuidString: String(itemID.dropFirst(Self.prefix.count))) else { return nil }
        self.id = id
    }

    public var itemID: String { Self.prefix + id.uuidString }
}
