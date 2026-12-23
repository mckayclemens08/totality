import SwiftUI

/// A small capsule label for glass surfaces.
public struct GlassChip: View {
    let text: String
    let showsStatusDot: Bool
    let wraps: Bool
    let systemImage: String?
    let isSelected: Bool
    let isWarning: Bool
    let onRemove: (() -> Void)?

    public init(
        _ text: String, showsStatusDot: Bool = false, wraps: Bool = false,
        systemImage: String? = nil, isSelected: Bool = false, isWarning: Bool = false,
        onRemove: (() -> Void)? = nil
    ) {
        self.text = text
        self.showsStatusDot = showsStatusDot
        self.wraps = wraps
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.isWarning = isWarning
        self.onRemove = onRemove
    }

    public var body: some View {
        let theme = Theme.current
        let ink = isSelected ? theme.accentOn.color : isWarning ? theme.danger.color : theme.textPrimary.color
        HStack(spacing: Metric.tileBleed) {
            if showsStatusDot {
                Circle()
                    .fill(ink)
                    .frame(width: Metric.tileBleed, height: Metric.tileBleed)
                    .accessibilityHidden(true)
            }
            if let systemImage {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            }
            Text(text)
                .monospacedDigit()
                .lineLimit(wraps ? nil : 1)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: wraps)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .frame(minWidth: Space.s5, minHeight: Space.s5)
                        .touchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(text)")
            }
        }
        .font(Typeface.micro)
        .foregroundStyle(ink)
        .padding(.horizontal, Metric.tileItemGap)
        .padding(.vertical, wraps ? Space.s1 : Space.s1 / 2)
        .frame(minHeight: Space.s5)
        .background(isSelected ? theme.accent.color : theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
        // A label this small still doubles in size, but stops before it crowds out what it labels.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        // A chip is often a button's label, so a finger gets more room than the capsule shows.
        .touchTarget(gap: Space.s1)
    }
}
