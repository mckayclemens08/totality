#if DEBUG
import SwiftUI

/// `-show NAME -as failed` and `-as offline` for the modules that keep something on this iPhone: the sample
/// stays on screen under the shared notice line. Debug builds only; nothing is read or asked of a service.
public enum DebugSavedState: String, Sendable {
    case failed, offline

    /// Modules whose saved screens are photographed this way.
    public static let modules: Set<String> = ["calendar", "clock", "weather", "hiking", "health", "web", "news"]

    public init?(module: String, state: String) {
        guard Self.modules.contains(module) else { return nil }
        self.init(rawValue: state)
    }

    /// Calendar and Clock show their notices below their own headers.
    public static func notice(module: String, state: String) -> DebugSavedState? {
        module == "calendar" || module == "clock" ? nil : DebugSavedState(module: module, state: state)
    }
}

/// The shared notice line over a module's sample.
public struct DebugSavedNotice: ViewModifier {
    private let state: DebugSavedState?

    public init(_ state: DebugSavedState?) { self.state = state }

    public func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: Space.s2) {
            switch state {
            case .failed: FailedRefreshCard(hasSaved: true) {}.padding(.horizontal, Space.s4)
            case .offline: OfflineLine().padding(.horizontal, Space.s4)
            case nil: EmptyView()
            }
        }
    }
}
#endif
