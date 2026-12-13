import SwiftUI
import TotalityUI

struct PhotoSheetLayout<Content: View>: View {
    let title: String
    let canDismiss: Bool
    let onClose: () -> Void
    let onDone: () -> Void
    let content: Content

    init(
        _ title: String,
        canDismiss: Bool = true,
        onClose: @escaping () -> Void,
        onDone: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.canDismiss = canDismiss
        self.onClose = onClose
        self.onDone = onDone
        self.content = content()
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s2) {
            ModuleHeader(title, onBack: nil) {
                HeaderPill("Done", isProminent: true, action: onDone)
                    .disabled(!canDismiss)
            }
            .overlay(alignment: .leading) {
                HeaderButton("Close", systemImage: "xmark", action: onClose)
                    .disabled(!canDismiss)
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)

            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    content
                }
                .padding(Space.s4)
            }
        }
        .font(Typeface.body)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
    }
}
