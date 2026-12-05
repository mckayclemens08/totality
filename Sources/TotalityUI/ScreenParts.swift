import SwiftUI

// The shared pieces of the 2026-11-17 redesign, which every module's screens use. Each is raised or
// accent-filled, never pressed in (issue 132), and reads only the tokens.

/// A screen's big bold title, with an optional line above it such as today's date.
public struct ScreenTitle: View {
    let title: String
    let subtitle: String?

    public init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            if let subtitle {
                Text(subtitle)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Text(title)
                .font(Typeface.display)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A raised round button in a screen's header. Its title is what VoiceOver says.
public struct HeaderButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    public init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(Typeface.body.weight(.medium))
                .foregroundStyle(Theme.current.textPrimary.color)
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .neumorphic(.subtle, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
    }
}

/// A word button in a header, as tall as `HeaderButton`: raised, or accent-filled for the main action.
public struct HeaderPill: View {
    let title: String
    let systemImage: String?
    let isProminent: Bool
    let iconOnly: Bool
    let expands: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    /// `iconOnly` shows just the icon (the title stays as the accessibility label) for a row that is tight.
    public init(_ title: String, systemImage: String? = nil, isProminent: Bool = false, iconOnly: Bool = false, expands: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isProminent = isProminent
        self.iconOnly = iconOnly && systemImage != nil
        self.expands = expands
        self.action = action
    }

    public var body: some View {
        let theme = Theme.current
        let prominent = isProminent && isEnabled
        Button(action: action) {
            HStack(spacing: Space.s2) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(prominent ? theme.accentOn.color : isEnabled ? theme.accent.color : theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
                if !iconOnly {
                    Text(title)
                        .lineLimit(expands ? 2 : 1)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: !expands, vertical: expands)
                }
            }
            .font(Typeface.callout.weight(.semibold))
            .foregroundStyle(prominent ? theme.accentOn.color : theme.textSecondary.color)
            .padding(.horizontal, Space.s4)
            .frame(maxWidth: expands ? .infinity : nil, minHeight: Metric.headerButton)
            .background {
                if expands {
                    Capsule().fill(prominent ? theme.accent.color : theme.surface.color)
                        .shadow(color: ProfileBackgroundStyle.glass.color, radius: Space.s2, y: Space.s1)
                } else if isProminent {
                    Capsule().fill(prominent ? theme.accent.color : theme.surfaceSunken.color)
                }
            }
            .modifier(RaisedUnless(isFlat: isProminent || expands, shape: Capsule()))
            .contentShape(Capsule())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
    }
}

/// One of a row of filters. The chosen one is filled with the accent; the rest are raised.
public struct FilterPill: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    public init(_ title: String, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        let theme = Theme.current
        Button(action: action) {
            Text(title)
                .font(Typeface.callout)
                // A pill keeps its whole word; the row scrolls instead of squashing it.
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isSelected ? theme.accentOn.color : theme.textSecondary.color)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
                .background {
                    if isSelected { Capsule().fill(theme.accent.color) }
                }
                .modifier(RaisedUnless(isFlat: isSelected, shape: Capsule()))
                .contentShape(Capsule())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A row of filter pills that scrolls sideways when it runs out of room.
public struct FilterPills<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    public init(_ items: [Item], selection: Binding<Item>, title: @escaping (Item) -> String) {
        self.items = items
        _selection = selection
        self.title = title
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                ForEach(items, id: \.self) { item in
                    FilterPill(title(item), isSelected: item == selection) {
                        withMotion(Motion.snappy) { selection = item }
                    }
                }
            }
            .padding(Space.s2)
        }
        // The glass shadow is wider than any padding here; clipping it drew a hard line under the
        // pills and cut them off before the screen's edge (2026-12-02).
        .scrollClipDisabled()
    }
}

extension View {
    /// A raised card around one item in a list: a row of mail, a task, an event.
    public func itemCard() -> some View {
        padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    /// The accent round + at the bottom right of a screen. Its title is what VoiceOver says.
    public func addButton(_ title: String, action: @escaping () -> Void) -> some View {
        overlay(alignment: .bottomTrailing) {
            AddButton(title, action: action)
                .padding(Space.s4)
        }
    }
}

/// The accent round + that starts something new. Usually placed with `.addButton(_:action:)`.
public struct AddButton: View {
    let title: String
    let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        let theme = Theme.current
        Button(action: action) {
            Image(systemName: "plus")
                .font(Typeface.title.weight(.semibold))
                .foregroundStyle(theme.accentOn.color)
                .frame(width: Metric.addButton, height: Metric.addButton)
                .background(Circle().fill(theme.accent.color))
                // The glass look's one soft shadow, straight down.
                .shadow(color: theme.shadowDark.color, radius: Elevation.raised.offset * 3, x: 0, y: Elevation.raised.offset * 2)
                .contentShape(Circle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
    }
}

/// How far along something is, as a ring: a `highlight` track with an accent arc from the top.
/// Whatever is passed as content sits in the middle.
public struct ProgressRing<Content: View>: View {
    let progress: Double
    let diameter: CGFloat
    let content: Content

    public init(progress: Double, diameter: CGFloat, @ViewBuilder content: () -> Content) {
        self.progress = progress
        self.diameter = diameter
        self.content = content()
    }

    public var body: some View {
        let theme = Theme.current
        let fraction = progress.isFinite ? min(max(progress, 0), 1) : 0
        ZStack {
            Circle()
                .stroke(theme.highlight.color, lineWidth: Metric.ringStroke)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(theme.accent.color, style: StrokeStyle(lineWidth: Metric.ringStroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
            content
        }
        .padding(Metric.ringStroke / 2)
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

extension ProgressRing where Content == EmptyView {
    public init(progress: Double, diameter: CGFloat) {
        self.init(progress: progress, diameter: diameter) { EmptyView() }
    }
}

/// Every tappable thing's press: a little smaller and fainter, on the press spring. Nothing sinks in
/// (issue 132). Under Reduce Motion it only fades.
public struct SoftPress: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.softPressed(configuration.isPressed)
    }
}

extension View {
    /// The look of a press, for a control that tracks its own touches rather than using `SoftPress`.
    public func softPressed(_ isPressed: Bool) -> some View {
        modifier(SoftPressed(isPressed: isPressed))
    }
}

private struct SoftPressed: ViewModifier {
    let isPressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed && !reduceMotion ? Motion.pressScale : 1)
            .opacity(isPressed ? Motion.pressOpacity : 1)
            .animation(Motion.press, value: isPressed)
    }
}

/// Raised, unless the control already has a fill of its own.
private struct RaisedUnless<S: Shape>: ViewModifier {
    let isFlat: Bool
    let shape: S

    func body(content: Content) -> some View {
        if isFlat {
            content
        } else {
            content.neumorphic(.subtle, in: shape)
        }
    }
}

/// A `HeaderButton` that opens a menu, such as sort and view choices.
public struct HeaderMenu<MenuContent: View>: View {
    let title: String
    let systemImage: String
    let content: MenuContent

    public init(_ title: String, systemImage: String, @ViewBuilder content: () -> MenuContent) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    public var body: some View {
        // The raised disc is drawn behind the menu, not inside its label. UIKit lifts and puts back a
        // menu's label as a snapshot when the menu closes or a sheet it opened is dismissed, and a
        // shadow inside that snapshot flashed as a stray shape around the button.
        Menu {
            content
        } label: {
            Image(systemName: systemImage)
                .font(Typeface.body.weight(.medium))
                .foregroundStyle(Theme.current.textPrimary.color)
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .contentShape(Circle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .background {
            Color.clear
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .neumorphic(.subtle, in: Circle())
        }
        .accessibilityLabel(title)
    }
}

extension View {
    /// Fades the top of a scrolling area, so content passing under a screen's header softens out
    /// instead of being cut off at a hard edge. Only the content's opacity changes, so it works in
    /// light and dark alike.
    public func topEdgeFade(_ height: CGFloat = Space.s5) -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: height)
                Rectangle()
            }
        }
    }
}
