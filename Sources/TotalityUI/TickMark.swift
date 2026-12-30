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

/// One of a few choices where only one can be on: its name, a line about it when it needs one, and the mark.
public struct ChoiceMarkRow: View {
    let title: String
    let detail: String?
    let isOn: Bool
    let action: () -> Void

    public init(_ title: String, detail: String? = nil, isOn: Bool, action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.isOn = isOn
        self.action = action
    }

    public var body: some View {
        let theme = Theme.current
        Button(action: action) {
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(title).font(Typeface.tileRow.weight(.medium)).foregroundStyle(theme.textPrimary.color)
                    if let detail {
                        Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                TickMark(isDone: isOn)
            }
            .padding(.vertical, Space.s1)
            .frame(minHeight: Space.s7)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The line between two rows of a glass card.
public struct RowLine: View {
    public init() {}

    public var body: some View {
        Theme.current.line.color.frame(height: Space.hairline).accessibilityHidden(true)
    }
}

/// A switch in a glass card: its name and, when turning it changes something else, what that is.
public struct SwitchRow: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    public init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    public var body: some View {
        let theme = Theme.current
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(title).font(Typeface.tileRow.weight(.medium)).foregroundStyle(theme.textPrimary.color)
                if let detail {
                    Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
        }
        .toggleStyle(GlassToggleStyle())
        .padding(.vertical, Space.s1)
        .frame(minHeight: Space.s7)
    }
}
