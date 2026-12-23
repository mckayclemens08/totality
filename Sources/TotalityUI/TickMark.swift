import SwiftUI

/// A small raised circle that fills with the accent and a check when a task is done or a person is picked.
public struct TickMark: View {
    let isDone: Bool
    let diameter: CGFloat

    public init(isDone: Bool, diameter: CGFloat = Space.s5) {
        self.isDone = isDone
        self.diameter = diameter
    }

    public var body: some View {
        let theme = Theme.current
        Image(systemName: "checkmark")
            .font(Typeface.micro.weight(.bold))
            .foregroundStyle(theme.accentOn.color)
            .opacity(isDone ? 1 : 0)
            .scaleEffect(isDone ? 1 : 0.4)
            .fixedIcon()
            .frame(width: diameter, height: diameter)
            .background {
                if isDone { Circle().fill(theme.accent.color) }
            }
            .background {
                Circle().fill(theme.surface.color.opacity(0))
                    .neumorphic(.subtle, in: Circle())
            }
            // On a light card the raised circle alone all but disappears, so an empty one has a ring.
            .overlay {
                if !isDone { Circle().strokeBorder(theme.textTertiary.color, lineWidth: 1.5) }
            }
            .motion(Motion.bouncy, value: isDone)
            .accessibilityHidden(true)
    }
}
