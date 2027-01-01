import SwiftUI

extension View {
    /// Clips a list at its sides and top, for swipe rows and page transitions, and leaves it open
    /// below so it runs on behind the floating bar instead of being sliced in a line above it.
    public func clippedAboveBar() -> some View {
        clipShape(OpenBelow())
    }
}

struct OpenBelow: Shape {
    /// More than a bar, a mini player and the home indicator together.
    static let reach: CGFloat = 1000

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + Self.reach))
    }
}

extension EnvironmentValues {
    /// How much of the screen's foot the floating bar and the mini player cover over an open module.
    @Entry public var bottomBarInset: CGFloat = 0
    /// What floats just above the bar, on every page that has one: the music player and the progress box.
    @Entry public var aboveBar: AnyView?
}

extension View {
    /// For a page inside a `NavigationStack`, its front one and every one it pushes. The shell's inset
    /// stops at the stack, so without this the page's last row, reply bar or tabs end up under the bar.
    public func clearsBottomBar() -> some View {
        modifier(ClearsBottomBar())
    }
}

private struct ClearsBottomBar: ViewModifier {
    @Environment(\.bottomBarInset) private var height

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: height).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
