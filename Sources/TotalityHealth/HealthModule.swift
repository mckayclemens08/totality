import Foundation
import TotalityCore

/// Health's entry in the registry. The app uses it for owner-local workout references.
public struct HealthModule: ContentHandler {
    public let module = ModuleID.health
    public let kinds: Set<ContentKind> = [.healthItem]

    public init() {}
}
