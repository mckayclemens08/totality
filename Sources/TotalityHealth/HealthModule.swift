import Foundation
import TotalityCore

/// Health's entry in the registry (issue 304). In this first step it offers nothing to other modules: its
/// goals stay on this iPhone, and Apple Health's numbers are only read on Health's own screens. Training's
/// sharing and the Hiking link come through the registry in the next step.
public struct HealthModule: ContentHandler {
    public let module = ModuleID.health
    public let kinds: Set<ContentKind> = []

    public init() {}
}
