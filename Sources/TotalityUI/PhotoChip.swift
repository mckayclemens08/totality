import SwiftUI

/// A high-contrast capsule for text and icons laid over a photo.
public struct PhotoChip<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .font(Typeface.micro)
            .foregroundStyle(PhotoOverlay.ink.color)
            .padding(.horizontal, Space.s2)
            .padding(.vertical, Space.s1)
            .background(ProfileBackgroundStyle.scrim.color, in: Capsule())
            .contentShape(Capsule())
    }
}
