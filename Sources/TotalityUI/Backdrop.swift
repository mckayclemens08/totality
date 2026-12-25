import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The app's background: `bg` with a light, very soft mono gradient across it, so the glass surfaces have
/// something to sit in front of (owner, 2026-12-02: "a light, very soft, gradient on the background, so
/// that the glass actually looks like it's reflecting in front of something").
///
/// It's opaque and pinned to the screen, not to the view it's in: a small element that shows the
/// background shows its own slice of the same gradient, so there are no seams.
public struct Backdrop: View {
    public init() {}

    public var body: some View {
        let theme = Theme.current
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            // A half-height sheet is drawn slightly shrunk and set in from the edges, so its own points are more
            // than it covers on screen. Without the difference its right and bottom edges stayed bare
            // (owner, 2026-12-23).
            let shrunk = CGSize(width: max(0, proxy.size.width - frame.width), height: max(0, proxy.size.height - frame.height))
            let whole = Self.screenSize(fallback: frame.size)
            let screen = CGSize(width: whole.width + shrunk.width, height: whole.height + shrunk.height)
            ZStack(alignment: .topLeading) {
                // Parts of a long page that are off screen never show; this only fills them.
                theme.bg.color
                Backdrop.gradient(theme, size: screen)
                    .frame(width: screen.width, height: screen.height)
                    // Without this iOS redraws the gradient to fit the visible part, so a page's list started
                    // it again under the header and showed an edge there.
                    .compositingGroup()
                    .offset(x: -frame.minX, y: -frame.minY)
            }
        }
        .clipped()
        // A screen's background runs under the status bar and the home indicator, never stopping short.
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// The backdrop drawn over one full screen, after the first glass mockup but lighter: a soft diagonal
    /// from top left to bottom right, with two wide, blurred bands of light across it at an angle.
    static func gradient(_ theme: Theme, size: CGSize) -> some View {
        ZStack {
            LinearGradient(
                colors: [theme.backdropGlow.color, theme.bg.color, theme.backdropShade.color],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            ForEach(Array(Glass.streaks.enumerated()), id: \.offset) { _, streak in
                LinearGradient(
                    colors: [theme.backdropGlow.color.opacity(0), theme.backdropGlow.color, theme.backdropGlow.color.opacity(0)],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: size.width * 1.8, height: size.height * streak.thickness)
                .rotationEffect(.degrees(Glass.streakAngle))
                .position(x: size.width * 0.5, y: size.height * streak.at)
                .opacity(streak.strength)
            }
            .blur(radius: Glass.streakBlur)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private static func screenSize(fallback: CGSize) -> CGSize {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let size = scenes.first?.screen.bounds.size { return size }
        #endif
        return fallback
    }
}

extension Theme {
    /// The light end of the backdrop gradient.
    public var backdropGlow: ColorToken { self == .dark ? ColorToken(0x2A2A2E) : ColorToken(0xFBFBFC) }
    /// The deep end of the backdrop gradient.
    public var backdropShade: ColorToken { self == .dark ? ColorToken(0x070708) : ColorToken(0xE2E2E5) }
}
