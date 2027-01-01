import SwiftUI
import TotalityUI

/// The frame every Web sheet shares: a title, a way out, and the sheet's own content.
struct WebSheet<Content: View>: View {
    let title: String
    let onClose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(title, backTitle: "Close", onBack: onClose)
                .keyboardShortcut(.cancelAction)
            .padding(.horizontal, Space.s4)
            .headerTop()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Backdrop())
        .sheetFitsContent()
        #if os(macOS)
        .frame(minWidth: Space.s8 * 8, minHeight: Space.s8 * 8)
        #endif
    }
}
