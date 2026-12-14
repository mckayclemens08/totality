import SwiftUI

/// The app's switch. iOS's own draws a white thumb on the tint, which in dark mode (accent near
/// white) left an on switch unreadable (walkthrough 2026-12-13). Here the on thumb is `accentOn`, so it
/// always contrasts with the accent track. Raised, never sunken.
public struct GlassToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let theme = Theme.current
        let width = Space.s7 + Space.s1 / 2
        let height = Space.s6 - Space.s1 / 4
        let inset = Space.s1 / 2
        let isOn = configuration.isOn
        return Button {
            withAnimation(Motion.snappy) { configuration.isOn.toggle() }
        } label: {
            HStack(spacing: Space.s3) {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? theme.accent.color : theme.textTertiary.color.opacity(0.35))
                    Circle()
                        .fill(isOn ? theme.accentOn.color : (ThemeStore.shared.isDark ? theme.textSecondary.color : theme.surface.color))
                        .shadow(color: .black.opacity(0.18), radius: Space.s1 / 2, y: Space.s1 / 4)
                        .padding(inset)
                }
                .frame(width: width, height: height)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}
