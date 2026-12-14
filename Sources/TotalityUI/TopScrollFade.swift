import SwiftUI

extension View {
    /// For a scroll view under a hidden navigation bar: once the page has scrolled `after` points, the
    /// backdrop fades in under the status bar and any pinned buttons, so scrolled text never prints
    /// over the clock or the back button (walkthrough 2026-12-13). No band: it is the backdrop itself,
    /// fading to clear, and it's gone at the top of the page.
    public func topScrollFade(after threshold: CGFloat = Space.s2) -> some View {
        modifier(TopScrollFade(threshold: threshold))
    }
}

private struct TopScrollFade: ViewModifier {
    let threshold: CGFloat
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        tracked(content)
            .overlay(alignment: .top) {
                Backdrop()
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.72),
                            .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .frame(height: Space.s5)
                    .ignoresSafeArea(edges: .top)
                    .opacity(isScrolled ? 1 : 0)
                    .animation(Motion.snappy, value: isScrolled)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    @ViewBuilder
    private func tracked(_ content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > threshold
            } action: { _, scrolled in
                isScrolled = scrolled
            }
        } else {
            content.onAppear { isScrolled = true }
        }
    }
}
