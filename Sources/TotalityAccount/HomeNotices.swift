import SwiftUI
import TotalityUI

/// What Account has to say on Home: a thin progress line while things arrive on a new phone,
/// otherwise one reminder to keep a copy of the recovery key (HOME-13, approved mockup 2026-12-26).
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
        let theme = Theme.current
        if Self.isBringingOver(model) {
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack(spacing: Space.s2) {
                    Text("Bringing your things over")
                        .font(Typeface.caption.weight(.medium))
                        .foregroundStyle(theme.textSecondary.color)
                    Spacer(minLength: 0)
                    let pct = Int(((model.sync?.progress ?? 0) * 100).rounded())
                    if pct > 0 {
                        Text("\(pct)%")
                            .font(Typeface.micro)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.chip.color)
                        Capsule()
                            .fill(theme.accent.color)
                            .frame(width: max(Space.s2, proxy.size.width * min(1, max(0, model.sync?.progress ?? 0.1))))
                    }
                }
                .frame(height: 4)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Bringing your things over")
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
