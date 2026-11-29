import SwiftUI

extension View {
    /// Follows the theme chosen on this device: Graphite asks the system for dark controls.
    public func followsTheme() -> some View {
        modifier(FollowsTheme())
    }
}

private struct FollowsTheme: ViewModifier {
    func body(content: Content) -> some View {
        let choice = ThemeStore.shared.choice
        content
            .tint(choice.palette.accent.color)
            .preferredColorScheme(choice.isDark ? .dark : .light)
    }
}

/// Picks the whole app's theme. The choice stays on this device.
public struct ThemePickerView: View {
    private let store: ThemeStore

    public init(store: ThemeStore = .shared) {
        self.store = store
    }

    public var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: 0) {
                ForEach(ThemeChoice.allCases) { choice in
                    if choice != ThemeChoice.allCases.first {
                        Rectangle()
                            .fill(theme.textSecondary.color.opacity(0.16))
                            .frame(height: Space.hairline)
                            .padding(.horizontal, Space.s4)
                            .accessibilityHidden(true)
                    }
                    ThemeRow(choice: choice, isChosen: store.choice == choice) {
                        withMotion(Motion.smooth) { store.choice = choice }
                    }
                }
            }
            .background(theme.surface.color, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(theme.bg.color)
        .navigationTitle("Theme")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(theme.bg.color, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Theme")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        #endif
    }
}

private struct ThemeRow: View {
    let choice: ThemeChoice
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        let palette = choice.palette
        Button(action: action) {
            HStack(spacing: Space.s3) {
                let swatch = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                swatch.fill(palette.bg.color)
                    .frame(width: Metric.headerButton, height: Metric.headerButton)
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .fill(palette.accent.color)
                            .frame(width: Metric.swatchDot, height: Metric.swatchDot)
                            .padding(Space.s2)
                    }
                VStack(alignment: .leading, spacing: Space.hairline * 2) {
                    Text(choice.name)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(choice.detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                if isChosen {
                    Image(systemName: "checkmark")
                        .font(Typeface.micro.weight(.heavy))
                        .foregroundStyle(theme.accentOn.color)
                        .frame(width: Metric.choiceMark, height: Metric.choiceMark)
                        .background(Circle().fill(theme.accent.color))
                } else {
                    Circle()
                        .strokeBorder(theme.textTertiary.color, lineWidth: Space.hairline * 2)
                        .frame(width: Metric.choiceMark, height: Metric.choiceMark)
                }
            }
            .padding(.vertical, Space.s3)
            .padding(.horizontal, Space.s4)
            .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel("\(choice.name), \(choice.detail)")
        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
    }
}
