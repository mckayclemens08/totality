import SwiftUI

/// A compact toolbar control. Use this for menu labels so they match neighboring buttons.
public struct ToolbarGlyph: View {
    /// Big enough to hit, small enough that a row of them stays a row.
    public static let diameter: CGFloat = Space.s6 + Space.s1

    let systemImage: String
    var isEnabled = true

    public nonisolated init(systemImage: String, isEnabled: Bool = true) {
        self.systemImage = systemImage
        self.isEnabled = isEnabled
    }

    public var body: some View {
        let theme = Theme.current
        // Filled symbols wherever one exists. Ones made only of lines, like + or a chevron, get a heavier
        // weight so they don't read as thin outlines beside the filled ones. Never a `.circle.fill` symbol:
        // the disc is already the circle, and a dark circle inside it looked heavy (owner, 2026-11-11).
        Image(systemName: systemImage)
            .font(Typeface.callout.weight(.semibold))
            .foregroundStyle(isEnabled ? theme.textSecondary.color : theme.textTertiary.color)
            .frame(width: Self.diameter, height: Self.diameter)
            .background(theme.surface.color, in: Circle())
            .shadow(color: isEnabled ? theme.shadowDark.color : .clear, radius: Elevation.subtle.offset,
                    y: Elevation.subtle.offset)
            .contentShape(Circle())
    }
}

/// A toolbar button in that look. Its title is what VoiceOver says.
public struct ToolbarIcon: View {
    let title: String
    let systemImage: String
    var isEnabled = true
    let action: () -> Void

    public init(_ title: String, systemImage: String, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isEnabled = isEnabled
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ToolbarGlyph(systemImage: systemImage, isEnabled: isEnabled)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }
}

public extension ToolbarContent {
    /// Totality draws the action itself. Keep it out of the system's shared glass group.
    @ToolbarContentBuilder
    func withoutSharedBackground() -> some ToolbarContent {
        if #available(iOS 26, macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
