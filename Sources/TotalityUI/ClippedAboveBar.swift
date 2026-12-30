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
