import SwiftUI

/// The app's switch. iOS's own draws a white thumb on the tint, which in dark mode (accent near
/// white) left an on switch unreadable (walkthrough 2026-12-13). Here the on thumb is `accentOn`, so it
/// always contrasts with the accent track. Raised, never sunken; dimmed when disabled; honours
/// Reduce Motion.
public struct GlassToggleStyle: ToggleStyle {
    private let showsLabel: Bool

    /// A row that already names the switch hides its label. VoiceOver still reads it.
    public init(showsLabel: Bool = true) { self.showsLabel = showsLabel }

    public func makeBody(configuration: Configuration) -> some View {
        GlassToggle(configuration: configuration, showsLabel: showsLabel)
    }
}

private struct GlassToggle: View {
    let configuration: ToggleStyleConfiguration
    let showsLabel: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let isOn = configuration.isOn
        Button {
            withMotion(Motion.snappy) { configuration.isOn.toggle() }
        } label: {
            HStack(spacing: Space.s3) {
                if showsLabel {
                    configuration.label
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                track(isOn: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }

    private func track(isOn: Bool) -> some View {
        let theme = Theme.current
        let inset = Space.s1 / 2
        return ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? theme.accent.color : theme.highlightStrong.color)
            Circle()
                .fill(isOn ? theme.accentOn.color : (ThemeStore.shared.isDark ? theme.textSecondary.color : theme.surface.color))
                .shadow(color: theme.shadowDark.color, radius: inset, y: inset / 2)
                .padding(inset)
        }
        .frame(width: Space.s7 + inset, height: Space.s6 - inset / 2)
    }
}
