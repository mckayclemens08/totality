import CoreText
import Observation
import SwiftUI

/// One colour value. Kept as hex so contrast can be tested without a renderer.
public struct ColorToken: Sendable, Equatable {
    public let hex: UInt32
    public let opacity: Double

    public init(_ hex: UInt32, opacity: Double = 1) {
        self.hex = hex
        self.opacity = opacity
    }

    public var color: Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

#if canImport(UIKit)
import UIKit

extension ColorToken {
    /// For views that SwiftUI doesn't draw itself.
    public var platformColor: UIColor { UIColor(color) }
}
#elseif canImport(AppKit)
import AppKit

extension ColorToken {
    /// For views that SwiftUI doesn't draw itself.
    public var platformColor: NSColor { NSColor(color) }
}
#endif

/// One theme's palette. Values and rules are in docs/design-tokens.md.
public struct Theme: Sendable, Equatable {
    public let bg, surface, surfaceSunken: ColorToken
    public let shadowLight, shadowDark: ColorToken
    public let textPrimary, textSecondary, textTertiary: ColorToken
    public let accent, accentOn, danger, success: ColorToken
    public let highlight, highlightStrong: ColorToken

    /// The palette of the theme chosen on this device. A view that reads it while drawing redraws when
    /// the choice changes.
    public static var current: Theme { ThemeStore.shared.palette }

    /// How opaque glass is in this palette. Dark glass is thinner, so tiles read as glass laid on the
    /// backdrop rather than slabs lifted off it (owner, 2026-12-02: dark tiles "pop out rather than glass").
    public var glassFill: Double { self == .dark ? Glass.darkFill : Glass.fill }
    /// Glass's hairline light edge. Dark glass has none, so it sits on the backdrop instead of popping off
    /// it (owner, 2026-12-03).
    public var glassEdge: Color { self == .dark ? .clear : shadowLight.color }

    /// Mono light: pale grey ground, white glass surfaces, near-black text, and a near-black accent
    /// (buttons are black with white text). Redesign approved 2026-12-02; values in docs/design-tokens.md.
    public static let light = Theme(
        bg: .init(0xECECED), surface: .init(0xFAFAFA), surfaceSunken: .init(0xE2E2E4),
        shadowLight: .init(0xFFFFFF, opacity: 0.95), shadowDark: .init(0x000000, opacity: 0.08),
        textPrimary: .init(0x111111), textSecondary: .init(0x55555A), textTertiary: .init(0x66666B),
        accent: .init(0x111111), accentOn: .init(0xFFFFFF), danger: .init(0xB3261E), success: .init(0x1E6F4C),
        highlight: .init(0xDCDCDF), highlightStrong: .init(0xC6C6CB)
    )

    /// Mono dark: a near-black ground, faintly lit glass surfaces, white text, and a white accent
    /// (buttons are white with black text).
    public static let dark = Theme(
        bg: .init(0x0E0E0F), surface: .init(0x1B1B1D), surfaceSunken: .init(0x161618),
        shadowLight: .init(0xFFFFFF, opacity: 0.08), shadowDark: .init(0x000000, opacity: 0.18),
        textPrimary: .init(0xF5F5F5), textSecondary: .init(0xB3B3B8), textTertiary: .init(0x98989D),
        accent: .init(0xF5F5F5), accentOn: .init(0x111111), danger: .init(0xFF8A80), success: .init(0x7FD1A6),
        highlight: .init(0x2C2C30), highlightStrong: .init(0x3E3E44)
    )

    // MARK: Approved mockup palette (2026-12-26 app.css)

    public var clay: ColorToken { self == .dark ? .init(0xEC8F6B) : .init(0xB9583A) }
    public var teal: ColorToken { self == .dark ? .init(0x62BDB2) : .init(0x23766F) }
    public var plum: ColorToken { self == .dark ? .init(0xC394CA) : .init(0x7A4A80) }
    public var gold: ColorToken { self == .dark ? .init(0xE0B05C) : .init(0x96650F) }
    public var pine: ColorToken { self == .dark ? .init(0x79BD9B) : .init(0x2F6B54) }
    public var blue: ColorToken { self == .dark ? .init(0x83B7E2) : .init(0x2F6794) }
    public var eventFill: ColorToken { self == .dark ? .init(0x46341F) : .init(0xFCECD8) }
    public var eventBar: ColorToken { .init(0xEDA04F) }
    public var eventDetail: ColorToken { self == .dark ? .init(0xF5F5F5) : .init(0x4A4A4D) }
    public var ringWarm: ColorToken { .init(0xE2734F) }
    public var highlightYellow: ColorToken { self == .dark ? .init(0x6B5712) : .init(0xFFE27A) }
    public var highlightBlue: ColorToken { self == .dark ? .init(0x1F4A72) : .init(0xB9DCFF) }
    public var highlightPink: ColorToken { self == .dark ? .init(0x6E2F45) : .init(0xFFC7D8) }
    public var highlightGreen: ColorToken { self == .dark ? .init(0x2F5A2A) : .init(0xBFE8B4) }
    public var paper: ColorToken { self == .dark ? .init(0x1B1B1E) : .init(0xFFFFFF) }
    public var line: ColorToken { self == .dark ? .init(0xFFFFFF, opacity: 0.10) : .init(0x111113, opacity: 0.10) }
    public var chip: ColorToken { self == .dark ? .init(0xFFFFFF, opacity: 0.10) : .init(0x111113, opacity: 0.07) }
}

/// How the app looks: always light, always dark, or following the iPhone. The owner kept only light and
/// dark ("get rid of the themes other than light/dark", 2026-12-02) and added Match iPhone.
public enum ThemeChoice: String, CaseIterable, Sendable, Identifiable {
    case system, light = "default", dark

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .system: "Match iPhone"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    public var detail: String {
        switch self {
        case .system: "Light or dark, following your iPhone"
        case .light: "White and pale grey"
        case .dark: "Near-black"
        }
    }

    /// Reads a stored choice, mapping the retired tinted themes to the nearest one left.
    public static func stored(_ raw: String?) -> ThemeChoice {
        switch raw {
        case nil: .system
        case "graphite": .dark
        case "blush", "sky", "sage", "lilac": .light
        case let raw?: ThemeChoice(rawValue: raw) ?? .system
        }
    }
}

/// Which look this device uses. Only the choice is kept, in this device's settings; it holds no content.
@Observable
public final class ThemeStore: @unchecked Sendable {
    public static let shared = ThemeStore()
    public static let defaultsKey = "app.theme"

    @ObservationIgnored private let defaults: UserDefaults

    public var choice: ThemeChoice {
        didSet { defaults.set(choice.rawValue, forKey: Self.defaultsKey) }
    }

    /// Whether the iPhone itself is in dark mode. The root view keeps it current; it only matters for
    /// Match iPhone.
    public var systemIsDark = false

    public var isDark: Bool {
        switch choice {
        case .system: systemIsDark
        case .light: false
        case .dark: true
        }
    }

    public var palette: Theme { isDark ? .dark : .light }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choice = ThemeChoice.stored(defaults.string(forKey: Self.defaultsKey))
    }
}

/// The writing page's type. The editor's stylesheet and a printed export read the same numbers, so an
/// exported doc looks like the page it was written on.
public enum WritingType {
    /// Body text, as a multiple of the system's body size.
    public static let bodyScale: CGFloat = 1.0625
    public static let lineHeight: CGFloat = 1.6
    public static let headingLineHeight: CGFloat = 1.3
    /// Headings 1 to 6, as multiples of body text.
    public static let headingScales: [CGFloat] = [1.75, 1.4, 1.2, 1.05, 1, 1]
    /// Space above headings 1 to 6.
    public static let headingSpace: [CGFloat] = [Space.s4, Space.s3, Space.s2, 0, 0, 0]
    /// Body text on paper, in points, where the page's own size would print too large.
    public static let printSize: CGFloat = 11
}

public enum Radius {
    public static let sm: CGFloat = 10
    /// The same as `card`, so a card, its fill and its tap area never have different corners.
    public static let md: CGFloat = card
    public static let lg: CGFloat = 28
    /// Home's tiles and module cards, as on the glass canvas (2026-12-02).
    public static let tile: CGFloat = 26
    /// A card around one item in a module's list.
    public static let card: CGFloat = 22
    /// Text boxes and the composer: a capsule at one line, softly rounded as the text grows.
    public static let field: CGFloat = 24
}

public enum Space {
    public static let s1: CGFloat = 4
    public static let s2: CGFloat = 8
    public static let s3: CGFloat = 12
    public static let s4: CGFloat = 16
    public static let s5: CGFloat = 24
    public static let s6: CGFloat = 32
    public static let s7: CGFloat = 48
    public static let s8: CGFloat = 64
    /// Rules on a timeline, which sit in the surface rather than on it.
    public static let hairline: CGFloat = 1
}

/// Text styles, so every size scales with Dynamic Type.
public enum Typeface {
    // Geist for text and Geist Serif for display (redesign 2026-12-02). Both are bundled under the SIL
    // Open Font License (Resources/Fonts/OFL.txt) and scale with Dynamic Type.
    static let sans = "Geist"
    static let serif = "Geist Serif"
    static let launchLetter = Font.custom(serif, fixedSize: 52)

    /// A screen's big title, like "Calendar": Geist Serif.
    public static let display = Font.custom(serif, size: 34, relativeTo: .largeTitle)
    /// Home's greeting, the largest words in the app.
    public static let hero = Font.custom(serif, size: 40, relativeTo: .largeTitle)
    /// A module screen's centred title in its header, like "Mail" on the glass canvas: Geist Serif.
    public static let screenTitle = Font.custom(serif, size: 30, relativeTo: .title)
    /// A stat tile's number, like Mail's unread count: Geist Light.
    public static let statNumber = Font.custom(sans, size: 28, relativeTo: .title).weight(.light)
    /// Reading text in the Reader, as on the glass canvas: Geist Serif, scaled by the reader's own size.
    public static let readingSize: CGFloat = 19
    public static func reading(scale: Double = 1) -> Font {
        Font.custom(serif, size: readingSize * scale, relativeTo: .body)
    }
    /// The type of a doc's words, on the writing page and in what stands there until it's ready.
    public enum WritingFace: Sendable {
        case sans, heading, systemSerif, mono
    }

    /// A doc's words at an exact size, which has already followed Dynamic Type.
    public static func writing(_ size: CGFloat, _ face: WritingFace, bold: Bool = false, italic: Bool = false) -> Font {
        switch face {
        case .sans: Font.custom(writingName(bold: bold, italic: italic), fixedSize: size)
        case .heading: Font.custom("GeistSerif-Regular", fixedSize: size)
        case .systemSerif: italic
            ? Font.system(size: size, weight: bold ? .bold : .regular, design: .serif).italic()
            : Font.system(size: size, weight: bold ? .bold : .regular, design: .serif)
        case .mono: Font.system(size: size, weight: bold ? .bold : .regular, design: .monospaced)
        }
    }

    private static func writingName(bold: Bool, italic: Bool) -> String {
        bold ? "Geist-Bold" : italic ? "Geist-Italic" : "Geist-Regular"
    }

    /// How tall one line of that type is on its own, as the system draws it.
    public static func writingLineHeight(_ size: CGFloat, _ face: WritingFace) -> CGFloat {
        // Geist and Geist Serif stand 1.3 times their size; the system's own faces about 1.2.
        switch face {
        case .sans, .heading: size * 1.3
        case .systemSerif, .mono: size * 1.2
        }
    }

    /// A section or sheet title: Geist Serif.
    public static let title = Font.custom(serif, size: 24, relativeTo: .title2)
    public static let headline = Font.custom(sans, size: 17, relativeTo: .headline).weight(.medium)
    public static let body = Font.custom(sans, size: 17, relativeTo: .body)
    public static let callout = Font.custom(sans, size: 16, relativeTo: .callout).weight(.medium)
    public static let caption = Font.custom(sans, size: 13, relativeTo: .footnote)
    public static let micro = Font.custom(sans, size: 11, relativeTo: .caption2).weight(.medium)
    /// A big number, like a count or a time: Geist Light, never heavy (owner, 2026-12-02).
    public static let number = Font.custom(sans, size: 34, relativeTo: .largeTitle).weight(.light)
    /// One number that is the whole point of a screen, like Weather's temperature on the glass canvas:
    /// Geist at its lightest.
    public static let heroNumber = Font.custom(sans, size: 88, relativeTo: .largeTitle).weight(.ultraLight)
    /// A tile's plain-case name at the top of a card, as in the approved mockup (2026-12-26).
    public static let tileName = Font.custom(sans, size: 13, relativeTo: .footnote).weight(.medium)
    /// A tile's label, set in capitals with a little tracking (`tileLabelTracking`), kept for older module headers.
    public static let tileLabel = Font.custom(sans, size: 11, relativeTo: .caption2).weight(.medium)
    public static let tileLabelTracking: CGFloat = 0.66
    /// A tile's second line under a name or title.
    public static let tileDetail = Font.custom(sans, size: 12, relativeTo: .caption)
    /// A task or other one-line item on a tile.
    public static let tileRow = Font.custom(sans, size: 15, relativeTo: .subheadline)
    public static let homeMusicArtist = Font.custom(sans, size: 14, relativeTo: .footnote)
    /// Keys and codes, where every character has to be told apart.
    public static let code = Font.body.monospaced()
}

/// Makes the bundled fonts available. Call once at launch, before anything draws.
public enum BundledFonts {
    nonisolated(unsafe) private static var done = false

    /// The bundled fonts and their licence.
    public static var folder: URL? { Bundle.module.url(forResource: "Fonts", withExtension: nil) }

    public static func register() {
        guard !done else { return }
        done = true
        guard let folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return }
        let fonts = files.filter { $0.pathExtension == "ttf" } as CFArray
        CTFontManagerRegisterFontURLs(fonts, .process, true, nil)
    }
}

/// Colours a person picks for their own content, like a text story's background. The app's own look is
/// mono; these are what the retired tinted themes used as accents, kept so existing stories look the same.
public enum ContentTone {
    public static let redInk = ColorToken(0xD94A40)
    public static let red = ColorToken(0xA83636)
    public static let green = ColorToken(0x2E6B47)
    public static let purple = ColorToken(0x5B45A8)
}

/// Muted colours for a book or document with no cover of its own, so a shelf isn't a row of blanks. The
/// same item always gets the same one. Each carries a white icon at WCAG AA for graphics (3:1).
public enum CoverTone {
    public static let all: [ColorToken] = [
        .init(0x4E6B80), .init(0xA83636), .init(0x2E6B47), .init(0x5B45A8), .init(0x8A5A2B), .init(0x3F5F8A),
    ]

    /// A stable pick from `all` for a key such as an item's ID.
    public static func tone(for key: String) -> ColorToken {
        let sum = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return all[sum % all.count]
    }
}

/// Fixed sizes of the shared controls in the redesign (owner approved the canvas on 2026-11-17).
public enum Metric {
    /// A round header button: the search button on Home, and each screen's header.
    public static let headerButton: CGFloat = 44
    /// The accent round + at the bottom right of a screen.
    public static let addButton: CGFloat = 56
    /// A bottom tab bar's height, as on the approved Social bar canvas (2026-11-19).
    public static let tabBar: CGFloat = 76
    /// One tab in a bottom tab bar: its icon over its name.
    public static let tabItemWidth: CGFloat = 60
    public static let tabItemHeight: CGFloat = 58
    /// The remove button on a tile while Home is being edited.
    public static let removeButton: CGFloat = 26
    /// A progress ring's stroke.
    public static let ringStroke: CGFloat = 7
    /// How far the chosen tile's outline stands off the tile while Home is being edited.
    public static let selectionOutline: CGFloat = 2
    /// The gap between Home's tiles, and how far a tile's content stands in from its edge.
    public static let tileGap: CGFloat = 14
    /// The widest seven day buttons spread, so on an iPad they stay together.
    public static let weekdayPickerWidth: CGFloat = 420
    /// The space between rows inside a tile, and between its label row and the first one.
    public static let tileRowGap: CGFloat = 11
    /// The space between a row's picture or dot and its words inside a tile.
    public static let tileItemGap: CGFloat = 10
    /// How far a full-bleed tile's pictures stand in from its edge.
    public static let tileBleed: CGFloat = 6
    /// The accent dot on a theme's swatch in the theme setting.
    public static let swatchDot: CGFloat = 14
    /// The round check, or empty ring, that marks the chosen one of a list.
    public static let choiceMark: CGFloat = 22
    /// A group's initials in a rounded square, and how round its corners are against its side.
    public static let groupFace: CGFloat = 40
    public static let groupFaceCorner: CGFloat = 0.3
    /// Open-once media status mark in chat bubbles and previews.
    public static let statusMark: CGFloat = 13
    /// The widest a sign-in form grows, so it stays a column on a Mac window or an iPad.
    public static let formWidth: CGFloat = 440
    /// Totality's mark on the launch screen.
    public static let launchMark: CGFloat = 84
    static let launchArtwork: CGFloat = 88
    /// One of the launch screen's three loading dots.
    public static let launchDot: CGFloat = 6
    /// A page dot under a set of pictures, or the dot that starts a timeline's "now" line.
    public static let pageDot: CGFloat = 6
    /// A picture picked for a post, and the smaller one beside its description.
    public static let attachment: CGFloat = 104
    public static let attachmentSmall: CGFloat = 72
    /// A chart that fills a card's width: the main one on a screen, and one of several.
    public static let chart: CGFloat = 160
    public static let chartSmall: CGFloat = 140
    /// The narrowest an album's cover gets before the grid drops a column.
    public static let albumCell: CGFloat = 150
    /// The narrowest a preset choice gets before its grid drops a column.
    public static let choiceCell: CGFloat = 120
    /// A wide cover across a card or a page.
    public static let cover: CGFloat = 180
    /// The sky card at the top of a place's forecast.
    public static let weatherHero: CGFloat = 320
    /// A shared post's picture inside a chat.
    public static let sharedPreview: CGFloat = 110
    /// The filmstrip a video is trimmed on, and one of its handles.
    public static let trimStrip: CGFloat = 52
    public static let trimHandle = CGSize(width: 7, height: 40)
    /// The picture beside a news story in a list.
    public static let newsThumb = CGSize(width: 86, height: 62)
    public static let homeNewsThumb = CGSize(width: 104, height: 86)
}

/// Every animation in the app is one of these springs, so things move alike everywhere. Springs carry a
/// finger's speed and never stop with a jolt, which is what made the old fixed curves feel abrupt.
public enum Motion {
    /// A press and its release: quick, with no overshoot.
    public static let press = Animation.spring(response: 0.22, dampingFraction: 0.9)
    /// Small controls: pills, ticks, switches and segments.
    public static let snappy = Animation.spring(response: 0.3, dampingFraction: 0.86)
    /// Things that change place or size: screens, sheets' contents, rows coming and going.
    public static let smooth = Animation.spring(response: 0.42, dampingFraction: 1)
    /// Something the person picked up or resized, which settles with a small give.
    public static let bouncy = Animation.spring(response: 0.38, dampingFraction: 0.72)

    /// How long typing rests before a suggestion list looks, so each letter doesn't start its own search.
    public static let typingPause = Duration.milliseconds(150)
    /// The same for a search that goes over the internet, so each letter isn't sent.
    public static let askingPause = Duration.milliseconds(350)

    /// A placeholder's slow breathing while something loads. It only fades, so it stays under Reduce Motion.
    public static let pulse = Animation.easeInOut(duration: 0.9).repeatForever(autoreverses: true)

    /// How small a pressed control gets, and how faint. Nothing sinks in (issue 132).
    public static let pressScale: CGFloat = 0.97
    public static let pressOpacity: Double = 0.82

    /// The animation to use, or a plain fade-speed one when Reduce Motion is on, so nothing slides or
    /// springs for someone who's asked it not to.
    public static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.18) : animation
    }

    /// Whether the person has asked for less motion, for code outside a view.
    @MainActor public static var isReduced: Bool {
        #if os(iOS)
        UIAccessibility.isReduceMotionEnabled
        #else
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }
}

/// The same, with something to do once it has settled.
@MainActor
public func withMotion(_ animation: Animation, _ body: () -> Void, completion: @escaping () -> Void) {
    withAnimation(Motion.resolved(animation, reduceMotion: Motion.isReduced), body, completion: completion)
}

/// `withAnimation` with one of the `Motion` springs, which turns to a short fade under Reduce Motion.
@MainActor
@discardableResult
public func withMotion<Result>(_ animation: Animation, _ body: () throws -> Result) rethrows -> Result {
    try withAnimation(Motion.resolved(animation, reduceMotion: Motion.isReduced), body)
}

extension View {
    /// `animation(_:value:)` with one of the `Motion` springs, honouring Reduce Motion.
    public func motion<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }
}

private struct MotionModifier<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(Motion.resolved(animation, reduceMotion: reduceMotion), value: value)
    }
}

/// How far a surface stands off the page. There is no pressed or inset elevation: the owner doesn't want
/// a sunken look anywhere ("I just don't like the sunken-in look", "anywhere", 2026-11-15, issue 132).
/// A selected thing gets `selectionWash`, and a press gets a little scale or opacity.
public enum Elevation: Sendable {
    case flat, subtle, raised

    var offset: CGFloat {
        switch self {
        case .flat: 0
        case .subtle: 3
        case .raised: 6
        }
    }
}

extension View {
    /// A glass surface in the given shape: fill, faint sheen, hairline light edge and one soft shadow.
    public func neumorphic<S: Shape>(_ elevation: Elevation = .raised, in shape: S) -> some View {
        modifier(NeumorphicSurface(elevation: elevation, shape: shape))
    }

    /// The chosen one of several: a flat, soft wash of the accent behind it, never pressed in.
    @ViewBuilder
    public func selectionWash<S: Shape>(_ isOn: Bool, in shape: S) -> some View {
        background {
            if isOn { shape.fill(Theme.current.highlight.color) }
        }
    }

    /// A toggle's surface: raised a little when off, and a flat accent wash when on.
    @ViewBuilder
    public func toggleSurface<S: Shape>(_ isOn: Bool, in shape: S) -> some View {
        if isOn { selectionWash(true, in: shape) } else { neumorphic(.subtle, in: shape) }
    }
}

private struct NeumorphicSurface<S: Shape>: ViewModifier {
    let elevation: Elevation
    let shape: S

    /// A glass surface (redesign 2026-12-02): the surface colour with a faint top sheen, a hairline light
    /// edge in light mode only, and one soft drop shadow. Still never pressed in.
    func body(content: Content) -> some View {
        let theme = Theme.current
        let offset = elevation.offset
        content.background {
            shape.fill(theme.surface.color.opacity(theme.glassFill))
                .overlay {
                    shape.fill(LinearGradient(
                        colors: [theme.shadowLight.color.opacity(Glass.sheen), .clear],
                        startPoint: .topLeading, endPoint: .center
                    ))
                }
                .overlay { shape.stroke(theme.glassEdge, lineWidth: Space.hairline) }
                .shadow(color: offset == 0 ? .clear : theme.shadowDark.color, radius: offset * 3, x: 0, y: offset * 2)
        }
        #if os(iOS)
        // Held down, it lifts as this shape, not as a card in a grey square.
        .contentShape(.contextMenuPreview, shape)
        #endif
    }
}

/// Numbers for the glass look.
public enum Glass {
    /// How strong the light sheen across the top of a surface is, as a share of the edge colour.
    public static let sheen: Double = 0.35
    /// A small chip on glass, like a message count: the text colour at this strength.
    public static let chip: Double = 0.12
    /// How opaque a surface is, so the backdrop gradient shows faintly through the glass. High enough
    /// that text contrast is still that of `surface`.
    public static let fill: Double = 0.8
    /// The same in dark mode: thinner, so the backdrop's bands show through.
    public static let darkFill: Double = 0.55
    /// The backdrop's light bands: where each crosses the screen's middle (a share of its height), how
    /// thick it is (also a share of the height), and how strong.
    public static let streaks: [(at: Double, thickness: Double, strength: Double)] = [
        (0.22, 0.16, 0.7), (0.68, 0.13, 0.5),
    ]
    public static let streakAngle: Double = -24
    public static let streakBlur: CGFloat = 48
}

/// Text and fades laid over people's photos (Social tiles, 2026-12-05). The same in light and dark, since
/// the photo underneath decides the background: white text on a soft dark fade.
public enum PhotoOverlay {
    /// Names, captions and icons on a photo.
    public static let ink = ColorToken(0xFFFFFF)
    /// Times and counts on a photo.
    public static let secondaryInk = ColorToken(0xFFFFFF, opacity: 0.88)
    /// The top fade behind a caption, strongest at the very top.
    public static let topFade = ColorToken(0x000000, opacity: 0.30)
    /// The bottom fade behind who posted it and the actions, strongest at the very bottom.
    public static let bottomFade = ColorToken(0x000000, opacity: 0.40)
    /// A chip or round button sitting on a photo.
    public static let chip = ColorToken(0x000000, opacity: 0.36)
    /// Behind a photo that doesn't fill the screen.
    public static let backdrop = ColorToken(0x000000)
    /// The soft drop shadow that keeps text readable on pale photos.
    public static let textShadow = ColorToken(0x000000, opacity: 0.30)
}

/// The call screen: the same dark ground in light and dark, so a call looks like a call wherever it comes in.
public enum CallTone {
    public static let rowFace: CGFloat = 42
    public static let face: CGFloat = 120
    public static let ringingTop: CGFloat = 84
    public static let ringingBottom: CGFloat = 70
    public static let activeTop: CGFloat = 90
    public static let activeBottom: CGFloat = 60
    public static let caller = Font.custom(Typeface.sans, size: 32, relativeTo: .largeTitle).weight(.medium)
    public static let incomingCaller = Font.custom(Typeface.sans, size: 36, relativeTo: .largeTitle).weight(.medium)
    public static let middle = ColorToken(0x2D3138)
    public static let top = ColorToken(0x5D6470)
    public static let bottom = ColorToken(0x121317)
    public static let ink = ColorToken(0xFFFFFF)
    public static let secondaryInk = ColorToken(0xFFFFFF, opacity: 0.85)
    /// A round control, off and on.
    public static let control = ColorToken(0xFFFFFF, opacity: 0.20)
    public static let controlOn = ColorToken(0xFFFFFF)
    public static let controlOnInk = ColorToken(0x111111)
    public static let answer = ColorToken(0x34A853)
    public static let end = ColorToken(0xD9483B)
}

/// The weather sky's own colours, the same in light and dark: it's a picture of outside. White text sits on
/// the upper sky and on the near hill, so those stay dark enough for AA.
public enum SkyTone {
    public static let ink = ColorToken(0xFFFFFF)
    /// Words on a white button that lies on a drawing.
    public static let pictureInk = ColorToken(0x111111)
    public static let day = [ColorToken(0x1F578A), ColorToken(0x3A739F), ColorToken(0xE9C9A0)]
    public static let dusk = [ColorToken(0x2E4A7D), ColorToken(0x7A5A85), ColorToken(0xF0A878)]
    public static let night = [ColorToken(0x0E1838), ColorToken(0x2B3763), ColorToken(0x545C8A)]
    public static let grey = [ColorToken(0x41576A), ColorToken(0x56707F), ColorToken(0x9FB0B8)]
    public static let storm = [ColorToken(0x273444), ColorToken(0x3D4C5E), ColorToken(0x75838F)]
    public static let greyNight = [ColorToken(0x151C2B), ColorToken(0x2A3345), ColorToken(0x4A5367)]
    public static let dayHills = [ColorToken(0x54718F), ColorToken(0x38526F), ColorToken(0x152A44)]
    public static let greyHills = [ColorToken(0x50697A), ColorToken(0x3A5062), ColorToken(0x1F2F3D)]
    public static let nightHills = [ColorToken(0x303D66), ColorToken(0x1D2748), ColorToken(0x0B1128)]
    public static let sun = ColorToken(0xFFE3AE)
    public static let moon = ColorToken(0xF3EED6)
    public static let cloud = ColorToken(0xC9D8E6)
    public static let greyCloud = ColorToken(0x2F4050)
    public static let darkCloud = ColorToken(0x1B2433)
    public static let lightning = ColorToken(0xDCE6FF)
    /// Laid over the upper sky, under the words.
    public static let shade = ColorToken(0x000000, opacity: 0.22)
    /// Laid over a drawing where a sentence crosses it: how dark, at each height down the card. White words
    /// meet AA over the lightest thing any sky puts there.
    public static let reading: [(height: Double, opacity: Double)] = [(0, 0.22), (0.36, 0.52), (0.72, 0.52), (0.92, 0)]
    /// A day's range bar, from its low to its high.
    public static let cool = ColorToken(0x6AA9D8)
    public static let warm = ColorToken(0xEC9D50)
}
