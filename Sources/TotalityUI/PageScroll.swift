import SwiftUI

/// The scrolling part of a page or sheet that has its own side margins. It reaches the screen's edges, so the
/// cards' shadows aren't cut off in a hard line, and what scrolls up stays under the header instead of over it.
public struct PageScroll<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            VStack { content }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                .padding(.bottom, Space.s4)
        }
        .scrollDismissesKeyboard(.interactively)
        .padding(.horizontal, -Space.s4)
        .padding(.top, -Space.s2)
    }
}
