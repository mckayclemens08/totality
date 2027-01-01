import SwiftUI
#if os(iOS)
import UIKit
#endif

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
                .fixedIcon()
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
    let isDestructive: Bool
    let primaryText: Bool
    let isOnPicture: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    /// `iconOnly` shows just the icon (the title stays as the accessibility label) for a row that is tight.
    public init(_ title: String, systemImage: String? = nil, isProminent: Bool = false, iconOnly: Bool = false, expands: Bool = false,
                isDestructive: Bool = false, primaryText: Bool = false, isOnPicture: Bool = false, action: @escaping () -> Void) {
        self.isOnPicture = isOnPicture
        self.title = title
        self.systemImage = systemImage
        self.isProminent = isProminent
        self.iconOnly = iconOnly && systemImage != nil
        self.expands = expands
        self.isDestructive = isDestructive
        self.primaryText = primaryText
        self.action = action
    }

    public var body: some View {
        let prominent = isProminent && isEnabled
        Button(role: isDestructive ? .destructive : nil, action: action) {
            PillFace(title: title, systemImage: systemImage, isProminent: prominent, iconOnly: iconOnly, expands: expands, isDestructive: isDestructive, primaryText: primaryText, isOnPicture: isOnPicture)
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
    }
}

/// How a pill looks, shared by the button and the share pill.
struct PillFace: View {
    let title: String
    let systemImage: String?
    var isProminent = false
    var iconOnly = false
    var expands = false
    var isDestructive = false
    var primaryText = false
    /// White with black words in both appearances, for the main button lying on a drawing.
    var isOnPicture = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    /// At the accessibility sizes a pill's words wrap, because one long pill would push the page off both sides.
    private var wraps: Bool { expands || typeSize.isAccessibilitySize }

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s2) {
            if let systemImage {
                Image(systemName: systemImage)
                    .dynamicTypeSize(...(iconOnly ? DynamicTypeSize.xxxLarge : .accessibility5))
                    .foregroundStyle(isOnPicture && isEnabled ? SkyTone.pictureInk.color : isProminent ? theme.accentOn.color : isEnabled ? theme.accent.color : theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            if !iconOnly {
                Text(title)
                    .lineLimit(wraps ? 2 : 1)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.6 : 1)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: !wraps, vertical: wraps)
            }
        }
        .font(Typeface.callout.weight(.semibold))
        .foregroundStyle(isOnPicture && isEnabled ? SkyTone.pictureInk.color : isProminent ? theme.accentOn.color : isDestructive ? theme.danger.color : primaryText ? theme.textPrimary.color : theme.textSecondary.color)
        // Two lines of large words need more room, or the round ends cut into them.
        .padding(.horizontal, typeSize.isAccessibilitySize && !iconOnly ? Space.s5 : Space.s4)
        .padding(.vertical, typeSize.isAccessibilitySize ? Space.s2 : 0)
        .frame(maxWidth: expands ? .infinity : nil, minHeight: Metric.headerButton)
        .background {
            if isProminent {
                Capsule().fill(isOnPicture ? SkyTone.ink.color : theme.accent.color)
            }
        }
        .modifier(RaisedUnless(isFlat: isProminent, shape: Capsule()))
        .contentShape(Capsule())
    }
}

/// Cards side by side, and one above the other at the sizes where their words would break.
public struct SideBySide<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private let alignment: VerticalAlignment
    private let spacing: CGFloat
    private let content: Content

    public init(alignment: VerticalAlignment = .top, spacing: CGFloat = Space.s3, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}

/// A `HeaderPill` that opens the iPhone's share sheet for a link, a file or some words.
public struct SharePill: View {
    private enum Item { case url(URL), text(String) }
    private let item: Item
    private let title: String
    private let isProminent: Bool
    private let expands: Bool

    public init(_ title: String = "Share", item: URL, isProminent: Bool = false, expands: Bool = false) {
        self.item = .url(item)
        self.title = title
        self.isProminent = isProminent
        self.expands = expands
    }

    public init(_ title: String = "Share", item: String, isProminent: Bool = false, expands: Bool = false) {
        self.item = .text(item)
        self.title = title
        self.isProminent = isProminent
        self.expands = expands
    }

    public var body: some View {
        Group {
            switch item {
            case .url(let url): ShareLink(item: url) { face }
            case .text(let text): ShareLink(item: text) { face }
            }
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
    }

    private var face: some View {
        PillFace(title: title, systemImage: "square.and.arrow.up", isProminent: isProminent, expands: expands)
    }
}

/// The small heading over a card, or at the top inside one, written as given. Every module's headings use
/// it, so they match and start at the card's edge.
public struct SectionLabel: View {
    private let title: String

    let sentenceCase: Bool

    public init(_ title: String, sentenceCase: Bool = false) {
        self.title = title
        self.sentenceCase = sentenceCase
    }

    public var body: some View {
        Text(title)
            .font(Typeface.tileLabel)
            // Also stops a system list from capitalising it.
            .textCase(nil)
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A page's sections as a row of words, the open one in the text colour. It scrolls sideways when they don't
/// all fit, and never breaks a word.
public struct WordTabs<Item: Hashable>: View {
    private let items: [Item]
    @Binding private var selection: Item
    private let title: (Item) -> String

    public init(_ items: [Item], selection: Binding<Item>, title: @escaping (Item) -> String) {
        self.items = items
        _selection = selection
        self.title = title
    }

    public var body: some View {
        let theme = Theme.current
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s4) {
                    ForEach(items, id: \.self) { item in
                        Button { selection = item } label: {
                            Text(title(item))
                                .font(Typeface.callout)
                                .fixedSize()
                                .foregroundStyle(selection == item ? theme.textPrimary.color : theme.textTertiary.color)
                                .frame(minHeight: Metric.headerButton)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityAddTraits(selection == item ? .isSelected : [])
                        .id(item)
                    }
                }
            }
            .scrollClipDisabled()
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: selection, initial: true) { proxy.scrollTo(selection) }
        }
    }
}

/// A setting with a few short choices: its name, then the pills at the end of the line, or under it when
/// large text leaves no room.
public struct ChoiceRow<Item: Hashable>: View {
    let name: String
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    public init(_ name: String, _ items: [Item], selection: Binding<Item>, title: @escaping (Item) -> String) {
        self.name = name
        self.items = items
        _selection = selection
        self.title = title
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s3) {
                label
                Spacer(minLength: 0)
                pills
            }
            VStack(alignment: .leading, spacing: Space.s1) {
                label
                FilterPills(items, selection: $selection, title: title)
            }
        }
        .frame(minHeight: Metric.headerButton)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private var label: some View {
        Text(name).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color).fixedSize()
    }

    private var pills: some View {
        HStack(spacing: Space.s2) {
            ForEach(items, id: \.self) { item in
                FilterPill(title(item), isSelected: item == selection) {
                    withMotion(Motion.snappy) { selection = item }
                }
            }
        }
    }
}

/// One of a row of filters. The chosen one is filled with the accent; the rest are raised.
public struct FilterPill: View {
    let title: String
    let systemImage: String?
    let badge: Int
    let isSelected: Bool
    let action: () -> Void

    public init(_ title: String, systemImage: String? = nil, badge: Int = 0, isSelected: Bool, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.title = title
        self.badge = badge
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        let theme = Theme.current
        Button(action: action) {
            HStack(spacing: Space.s2) {
                if let systemImage {
                    Image(systemName: systemImage).font(Typeface.callout).fixedIcon().accessibilityHidden(true)
                }
                Text(title)
                    .font(Typeface.callout)
                    // A pill keeps its whole word; the row scrolls instead of squashing it.
                    .lineLimit(1)
                    .fixedSize()
                if badge > 0 && !isSelected {
                    Text(badge > 99 ? "99+" : "\(badge)")
                        .font(Typeface.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(theme.accentOn.color)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(theme.accent.color, in: Capsule())
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? theme.accentOn.color : theme.textPrimary.color)
            .padding(.horizontal, Space.s4)
            .frame(minHeight: Metric.headerButton)
            .background {
                if isSelected { Capsule().fill(theme.accent.color) }
            }
            .modifier(RaisedUnless(isFlat: isSelected, shape: Capsule()))
            .touchTarget(gap: Space.s2)
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A row of filter pills that scrolls sideways when it runs out of room.
public struct FilterPills<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    /// Inside a card they go onto a second line instead: scrolling sideways carries them past the card's edges.
    let wraps: Bool
    let icon: (Item) -> String?
    let title: (Item) -> String

    public init(_ items: [Item], selection: Binding<Item>, wraps: Bool = false, icon: @escaping (Item) -> String? = { _ in nil },
                title: @escaping (Item) -> String) {
        self.icon = icon
        self.items = items
        _selection = selection
        self.wraps = wraps
        self.title = title
    }

    public var body: some View {
        if wraps {
            ProfileChipFlow(spacing: Space.s2) { pills }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Space.s1)
        } else {
            sideways
        }
    }

    private var pills: some View {
        ForEach(items, id: \.self) { item in
            FilterPill(title(item), systemImage: icon(item), isSelected: item == selection) {
                withMotion(Motion.snappy) { selection = item }
            }
        }
    }

    private var sideways: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                    pills
                }
                .padding(.vertical, Space.s2)
            }
            // The glass shadow is wider than any padding here; clipping it drew a hard line under the
            // pills and cut them off before the screen's edge (2026-12-02).
            .scrollClipDisabled()
            // The chosen pill is never left off the side, whatever chose it.
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) { _, chosen in
                withMotion(Motion.smooth) { proxy.scrollTo(chosen, anchor: .center) }
            }
        }
    }
}

extension View {
    /// For an icon in a button or badge of a fixed size: it grows with the text only as far as the shape
    /// around it allows, so at the largest sizes it still sits inside.
    public func fixedIcon() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// A raised card around one item in a list: a row of mail, a task, an event.
    public func itemCard() -> some View {
        padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    /// The accent round + at the bottom right of a screen. Its title is what VoiceOver says.
    /// Hidden while the screen is empty, where the empty card has the same button.
    public func addButton(_ title: String, isShown: Bool = true, action: @escaping () -> Void) -> some View {
        overlay(alignment: .bottomTrailing) {
            if isShown {
                AddButton(title, action: action)
                    .padding(Space.s4)
            }
        }
    }
}

/// The + a page inside another screen wants, which that screen puts above its own bottom bar.
private struct AddOffer: Equatable {
    let title: String
    let action: () -> Void

    static func == (a: AddOffer, b: AddOffer) -> Bool { a.title == b.title }
}

private struct AddOfferKey: PreferenceKey {
    static var defaultValue: AddOffer? { nil }
    static func reduce(value: inout AddOffer?, nextValue: () -> AddOffer?) { value = value ?? nextValue() }
}

/// A bar a page inside another screen wants along the bottom, in place of the +.
private struct BarOffer: Equatable {
    /// Changes whenever what it shows does.
    let id: String
    let content: AnyView

    static func == (a: BarOffer, b: BarOffer) -> Bool { a.id == b.id }
}

private struct BarOfferKey: PreferenceKey {
    static var defaultValue: BarOffer? { nil }
    static func reduce(value: inout BarOffer?, nextValue: () -> BarOffer?) { value = value ?? nextValue() }
}

extension View {
    /// Asks the screen around this page for a bar along the bottom, such as Undo. `id` says what it shows; nil is no bar.
    public func offersBar(_ id: String?, @ViewBuilder content: () -> some View) -> some View {
        preference(key: BarOfferKey.self, value: id.map { BarOffer(id: $0, content: AnyView(content())) })
    }

    /// Asks the screen around this page for the round +, as `.addButton` places it on a screen of its own.
    public func offersAdd(_ title: String, isShown: Bool = true, action: @escaping () -> Void) -> some View {
        // The end of the page scrolls clear of the +.
        padding(.bottom, isShown ? Metric.addButton + Space.s4 : 0)
            .preference(key: AddOfferKey.self, value: isShown ? AddOffer(title: title, action: action) : nil)
    }

    /// Shows the + or the bar the page inside asked for, this far above the bottom.
    public func placesOfferedAdd(above bottom: CGFloat) -> some View {
        overlayPreferenceValue(BarOfferKey.self, alignment: .bottom) { offer in
            if let offer {
                offer.content
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, bottom + Space.s4)
            }
        }
        .overlayPreferenceValue(AddOfferKey.self, alignment: .bottomTrailing) { offer in
            if let offer {
                AddButton(offer.title, action: offer.action)
                    .padding(.trailing, Space.s4)
                    .padding(.bottom, bottom + Space.s4)
            }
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
                .fixedIcon()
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
            .motion(Motion.press, value: isPressed)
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
                .fixedIcon()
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

/// A menu that looks like a `HeaderPill`. The raised capsule is behind the menu, as in `HeaderMenu`.
public struct PillMenu<MenuContent: View>: View {
    let title: String
    let systemImage: String?
    let content: MenuContent

    public init(_ title: String, systemImage: String? = nil, @ViewBuilder content: () -> MenuContent) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    public var body: some View {
        let theme = Theme.current
        Menu {
            content
        } label: {
            HStack(spacing: Space.s2) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(theme.accent.color)
                        .accessibilityHidden(true)
                }
                Text(title).lineLimit(typeSize.isAccessibilitySize ? 2 : 1).fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
            }
            .font(Typeface.callout.weight(.semibold))
            .foregroundStyle(theme.textSecondary.color)
            .padding(.horizontal, Space.s4)
            .frame(minHeight: Metric.headerButton)
            .contentShape(Capsule())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .background { Color.clear.neumorphic(.subtle, in: Capsule()) }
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

/// A page inside a group that has a header of its own asks Home to put its group pills away.
public struct HidesHomeGroupBar: PreferenceKey {
    public static var defaultValue: Bool { false }
    public static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// A page with a bar of its own at the foot (a selection, a comment field) asks the app to put its bar away.
public struct HidesModuleBar: PreferenceKey {
    public static var defaultValue: Bool { false }
    public static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    /// Adds this page's wish to what the pages inside it asked. Setting the preference instead would
    /// overwrite theirs, so a page with its own comment bar kept the app's bar under it.
    public func hidesModuleBar(_ hides: Bool) -> some View {
        transformPreference(HidesModuleBar.self) { $0 = $0 || hides }
    }
}

/// The way to iPhone Settings after a no to something iOS asked, the same everywhere.
public struct SystemSettingsPill: View {
    @Environment(\.openURL) private var openURL

    private let title: String
    private let isProminent: Bool

    public init(_ title: String = "Open Settings", isProminent: Bool = false) {
        self.title = title
        self.isProminent = isProminent
    }

    public var body: some View {
        #if os(iOS)
        HeaderPill(title, systemImage: isProminent ? nil : "gearshape", isProminent: isProminent) {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
        #endif
    }
}
