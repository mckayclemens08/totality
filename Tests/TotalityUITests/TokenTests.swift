import Foundation
import Testing
@testable import TotalityUI

private func luminance(_ token: ColorToken) -> Double {
    func channel(_ shift: UInt32) -> Double {
        let value = Double((token.hex >> shift) & 0xFF) / 255
        return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
}

private func contrast(_ a: ColorToken, _ b: ColorToken) -> Double {
    let high = max(luminance(a), luminance(b))
    let low = min(luminance(a), luminance(b))
    return (high + 0.05) / (low + 0.05)
}

private let everyTheme = ["light", "dark"]

private func palette(_ name: String) -> Theme { name == "dark" ? .dark : .light }

@Suite("Design tokens")
struct TokenTests {
    @Test("Body and muted text meet AA on every surface", arguments: everyTheme)
    func textContrast(_ choice: String) {
        let theme = palette(choice)
        for background in [theme.bg, theme.surface, theme.surfaceSunken] {
            for text in [theme.textPrimary, theme.textSecondary, theme.accent, theme.danger, theme.success] {
                #expect(contrast(text, background) >= 4.5, "\(choice): \(String(text.hex, radix: 16)) on \(String(background.hex, radix: 16))")
            }
        }
    }

    @Test("Text meets AA on the backdrop gradient and on glass over either end of it", arguments: everyTheme)
    func backdropContrast(_ choice: String) {
        let theme = palette(choice)
        func mix(_ top: ColorToken, _ under: ColorToken, _ share: Double) -> ColorToken {
            func channel(_ shift: UInt32) -> UInt32 {
                let a = Double((top.hex >> shift) & 0xFF), b = Double((under.hex >> shift) & 0xFF)
                return UInt32((a * share + b * (1 - share)).rounded()) << shift
            }
            return ColorToken(channel(16) | channel(8) | channel(0))
        }
        let ends = [theme.backdropGlow, theme.backdropShade]
        // Body, muted and status text can sit straight on the backdrop.
        for background in ends {
            for text in [theme.textPrimary, theme.textSecondary, theme.danger, theme.success] {
                #expect(contrast(text, background) >= 4.5, "\(choice): \(String(text.hex, radix: 16)) on \(String(background.hex, radix: 16))")
            }
        }
        // Placeholders live in fields, which are glass over the backdrop.
        for background in ends.map({ mix(theme.surface, $0, theme.glassFill) }) {
            for text in [theme.textPrimary, theme.textSecondary, theme.textTertiary, theme.danger, theme.success] {
                #expect(contrast(text, background) >= 4.5, "\(choice): \(String(text.hex, radix: 16)) on glass \(String(background.hex, radix: 16))")
            }
        }
    }

    @Test("Tertiary text is only ever large-text contrast", arguments: everyTheme)
    func tertiaryContrast(_ choice: String) {
        let theme = palette(choice)
        #expect(contrast(theme.textTertiary, theme.surface) >= 3)
    }

    @Test("Text on a highlight meets AA", arguments: everyTheme)
    func highlights(_ choice: String) {
        let theme = palette(choice)
        for fill in [theme.highlight, theme.highlightStrong] {
            #expect(contrast(theme.textPrimary, fill) >= 4.5)
        }
    }

    @Test("Text on an accent fill meets AA", arguments: everyTheme)
    func accentFill(_ choice: String) {
        let theme = palette(choice)
        #expect(contrast(theme.accentOn, theme.accent) >= 4.5)
    }

    @Test("Nothing is pure black", arguments: everyTheme)
    func noPureBlack(_ choice: String) {
        let theme = palette(choice)
        #expect(theme.bg.hex != 0 && theme.surface.hex != 0 && theme.surfaceSunken.hex != 0)
    }

    @Test("Background and glass surface stay close, so the edge and shadow carry the shape", arguments: everyTheme)
    func surfacesStayClose(_ choice: String) {
        let theme = palette(choice)
        #expect(contrast(theme.bg, theme.surface) < 1.2)
    }

    @Test("Dark is dark and light is light, and the accent is the text colour")
    func modes() {
        #expect(luminance(Theme.dark.textPrimary) > luminance(Theme.dark.bg))
        #expect(luminance(Theme.light.textPrimary) < luminance(Theme.light.bg))
        #expect(Theme.dark.accent == Theme.dark.textPrimary && Theme.light.accent == Theme.light.textPrimary)
    }

    @Test("Match iPhone follows the phone; Light and Dark ignore it")
    func matchIPhone() throws {
        let defaults = try #require(UserDefaults(suiteName: "TokenTests.system"))
        defaults.removePersistentDomain(forName: "TokenTests.system")
        let store = ThemeStore(defaults: defaults)
        #expect(store.choice == .system)
        store.systemIsDark = true
        #expect(store.palette == .dark)
        store.choice = .light
        #expect(store.palette == .light)
        store.choice = .dark
        store.systemIsDark = false
        #expect(store.palette == .dark)
        defaults.removePersistentDomain(forName: "TokenTests.system")
    }

    @Test("Retired tinted themes map to light, and Graphite to dark")
    func retiredThemes() {
        for raw in ["blush", "sky", "sage", "lilac", "default"] { #expect(ThemeChoice.stored(raw) == .light) }
        #expect(ThemeChoice.stored("graphite") == .dark)
        #expect(ThemeChoice.stored(nil) == .system)
        #expect(ThemeChoice.allCases == [.system, .light, .dark])
    }

    @Test("Geist and Geist Serif are bundled and register")
    func fonts() throws {
        BundledFonts.register()
        let folder = try #require(BundledFonts.folder)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains("GeistSerif-Regular.ttf") && names.contains("Geist-Light.ttf") && names.contains("OFL.txt"))
    }

    @Test("Profile text meets AA over a white photo")
    func profileBackgroundContrast() {
        func gray(_ value: Double) -> ColorToken {
            let channel = UInt32((value * 255).rounded())
            return ColorToken(channel * 0x010101)
        }
        let background = 1 - ProfileBackgroundStyle.scrim.opacity
        let ink = ProfileBackgroundStyle.secondaryInk.opacity
        #expect(contrast(ProfileBackgroundStyle.ink, gray(background)) >= 4.5)
        #expect(contrast(gray(ink + background * (1 - ink)), gray(background)) >= 4.5)
    }

    @Test("The choice is kept on the device and read back")
    func choiceIsKept() throws {
        let defaults = try #require(UserDefaults(suiteName: "TokenTests.theme"))
        defaults.removePersistentDomain(forName: "TokenTests.theme")
        #expect(ThemeStore(defaults: defaults).choice == .system)
        ThemeStore(defaults: defaults).choice = .dark
        #expect(ThemeStore(defaults: defaults).choice == .dark)
        defaults.removePersistentDomain(forName: "TokenTests.theme")
    }
}
