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
    }

    public init(module: ModuleID) {
        id = module.rawValue + ".home"
        self.module = module
        isItem = false
        allowsOneTimeRead = false
        isEphemeral = false
    }
}
