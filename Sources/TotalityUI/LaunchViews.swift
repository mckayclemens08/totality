import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Totality's mark, as on the app icon: two soft slabs split on the diagonal, on a raised tile.
public struct BrandMark: View {
    let size: CGFloat

    public init(size: CGFloat = Metric.launchMark) {
        self.size = size
    }

    public var body: some View {
        Group {
            if let logo = Self.logo {
                // The real Totality logo, the app's `LaunchLogo` image (owner, 2026-11-28 and 2026-12-02).
                logo
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            } else {
                // Tests and previews run without the app's assets.
                BrandGlyph()
                    .fill(Theme.current.textPrimary.color)
                    .frame(width: size * 0.55, height: size * 0.55)
                    .frame(width: size, height: size)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            }
        }
        .accessibilityHidden(true)
    }

    /// The `LaunchLogo` image from the app's asset catalog, when there is one.
    static var logo: Image? {
        #if canImport(UIKit)
        UIImage(named: "LaunchLogo", in: .main, with: nil).map { Image(uiImage: $0) }
        #else
        nil
        #endif
    }
}

/// The two slabs of the app icon, drawn in a 100-point square and scaled to fit.
struct BrandGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 100
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale)
        }
        var path = Path()
        path.move(to: p(22, 6))
        path.addLine(to: p(66, 6))
        path.addCurve(to: p(69, 14), control1: p(70, 6), control2: p(72, 11))
        path.addLine(to: p(14, 69))
        path.addCurve(to: p(6, 66), control1: p(11, 72), control2: p(6, 70))
        path.addLine(to: p(6, 22))
        path.addCurve(to: p(22, 6), control1: p(6, 13), control2: p(13, 6))
        path.closeSubpath()
        path.move(to: p(78, 94))
        path.addLine(to: p(34, 94))
        path.addCurve(to: p(31, 86), control1: p(30, 94), control2: p(28, 89))
        path.addLine(to: p(86, 31))
        path.addCurve(to: p(94, 34), control1: p(89, 28), control2: p(94, 30))
        path.addLine(to: p(94, 78))
        path.addCurve(to: p(78, 94), control1: p(94, 87), control2: p(87, 94))
        path.closeSubpath()
        return path
    }
}

/// The short branded screen while Totality restores the session and opens each module's saved content,
/// so Home is filled in when it appears (owner, 2026-11-25). It never holds anyone longer than `limit`.
public struct LaunchView: View {
    /// The longest the launch screen stays up, even when a module is slow to open: the 1 s launch target (B1).
    public static let limit = Duration.seconds(1)

    public var showsProgress: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    public init(showsProgress: Bool = false) {
        self.showsProgress = showsProgress
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s5) {
            if showsProgress {
                // Approved first-open artwork (`launch-light.jpg` / `launch-dark.jpg`): white serif T in a dark rounded square.
                Text("T")
                    .font(Typeface.launchLetter)
                    .foregroundStyle(Theme.light.accentOn.color)
                    .frame(width: Metric.launchArtwork, height: Metric.launchArtwork)
                    .background(
                        Theme.light.accent.color,
                        in: RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                    )
                    .accessibilityHidden(true)
                Capsule()
                    .fill(theme.highlightStrong.color)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(theme.accent.color)
                            .scaleEffect(x: 0.58, y: 1, anchor: .leading)
                            .opacity(!reduceMotion && lit ? Motion.pressOpacity : 1)
                            .animation(reduceMotion ? nil : Motion.pulse, value: lit)
                    }
                    .frame(width: Space.s8 * 2 + Space.s3, height: Space.s1)
                    .accessibilityHidden(true)
                Text("Bringing your things over")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop().ignoresSafeArea())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsProgress ? "Bringing your things over" : "Totality is opening")
        .onAppear { lit = true }
    }
}
