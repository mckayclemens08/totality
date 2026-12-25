import SwiftUI
import TotalityUI

/// What Account has to say on Home: things on their way to a new phone, then one reminder to keep a copy of the
/// recovery key (approved mockup, 2026-12-25).
public struct AccountHomeNotices: View {
    private let model: AccountModel
    /// The reminder waits until there's something to lose.
    private let hasSomethingToLose: Bool
    private let onKeepCopy: () -> Void

    public init(model: AccountModel, hasSomethingToLose: Bool, onKeepCopy: @escaping () -> Void) {
        self.model = model
        self.hasSomethingToLose = hasSomethingToLose
        self.onKeepCopy = onKeepCopy
    }

    /// The first sync after joining, until it finishes or stops trying.
    @MainActor public static func isBringingOver(_ model: AccountModel) -> Bool {
        guard let backup = model.backup, let sync = model.sync, backup.hasJustJoined else { return false }
        return sync.lastSynced == nil && sync.status != .failed
    }

    @MainActor public static func shows(_ model: AccountModel, hasSomethingToLose: Bool) -> Bool {
        isBringingOver(model) || ((hasSomethingToLose || model.backup?.hasContent == true) && model.backup?.remindsToCopy == true)
    }

    public var body: some View {
        if Self.isBringingOver(model) {
            StepCard("Bringing your things over", detail: "Notes, files, events and messages", systemImage: "icloud") {
                ProgressView(value: model.sync?.progress ?? 0)
                    .tint(Theme.current.accent.color)
                    .accessibilityLabel("Bringing your things over")
            }
        } else if let backup = model.backup, hasSomethingToLose || backup.hasContent, backup.remindsToCopy {
            StepCard("Keep a copy of your recovery key", detail: "It opens your things if you lose every device", systemImage: "key") {
                HStack(spacing: Space.s2) {
                    HeaderPill("Keep a copy", isProminent: true, expands: true, action: onKeepCopy)
                    HeaderPill("Not now", expands: true) { withMotion(Motion.smooth) { backup.settleCopy() } }
                }
            }
        }
    }
}
