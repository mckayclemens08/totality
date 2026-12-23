import SwiftUI

extension View {
    /// For a scroll view under a hidden navigation bar: once the page has scrolled `after` points, the
    /// backdrop fades in under the status bar and any pinned buttons, so scrolled text never prints
    /// over the clock or the back button (walkthrough 2026-12-13). No band: it is the backdrop itself,
    /// solid over the top safe area and fading to clear just below it, and it's gone at the top of the page.
    /// Before iOS 18 there's no scroll position to follow, so it stays off rather than always on.
    public func topScrollFade(after threshold: CGFloat = Space.s2) -> some View {
        modifier(TopScrollFade(threshold: threshold))
    }

    /// For a conversation above its composer: scrolled words fade out there instead of being cut in a line.
    /// It's as tall as the space left under the last message, so nothing fades at the end of the page.
    public func bottomScrollFade() -> some View {
        mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: Space.s3)
            }
            .ignoresSafeArea(edges: [.top, .horizontal])
        }
    }
}

private struct TopScrollFade: ViewModifier {
    let threshold: CGFloat
    @State private var isScrolled = false
    /// The status bar plus anything pinned with `safeAreaInset(edge: .top)` outside this view.
    @State private var topInset: CGFloat = 0

    func body(content: Content) -> some View {
        tracked(content)
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
            .overlay(alignment: .top) {
                let height = topInset + Space.s5
                VStack(spacing: 0) {
                    Backdrop()
                        .mask {
                            LinearGradient(stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: topInset / max(height, 1)),
                                .init(color: .clear, location: 1),
                            ], startPoint: .top, endPoint: .bottom)
                        }
                        .frame(height: height)
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea(edges: .top)
                .opacity(isScrolled ? 1 : 0)
                .motion(Motion.snappy, value: isScrolled)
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
            content
        }
    }
}
