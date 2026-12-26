import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The one shared helper for light haptics across Totality.
/// Allowed moments only: a switch toggle, a completed task, a send, a drop, or a failure.
/// Never fire on scrolling or opening a screen.
@MainActor
public enum Haptics {
    public enum Event: Sendable, Equatable {
        case toggle
        case done
        case send
        case drop
        case fail
    }

    /// Optional hook for tests to observe haptic events without touching hardware.
    public static var observer: ((Event) -> Void)?

    public static func play(_ event: Event) {
        observer?(event)
        #if os(iOS)
        switch event {
        case .toggle:
            UISelectionFeedbackGenerator().selectionChanged()
        case .done:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .send:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .drop:
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case .fail:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        #endif
    }
}
