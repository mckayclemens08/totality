import SwiftUI

/// A compact toolbar control. Use this for menu labels so they match neighboring buttons.
public struct ToolbarGlyph: View {
    /// Apple's smallest comfortable tap size. The icon in it stays small.
    public static let diameter: CGFloat = Metric.headerButton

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
        // the navigation bar supplies the surrounding surface on newer iOS versions.
        Image(systemName: systemImage)
            .font(Typeface.callout.weight(.semibold))
            .foregroundStyle(isEnabled ? theme.textSecondary.color : theme.textTertiary.color)
            .fixedIcon()
            .frame(width: Self.diameter, height: Self.diameter)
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
