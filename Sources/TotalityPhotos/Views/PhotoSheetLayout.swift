import SwiftUI
import TotalityUI

struct PhotoSheetLayout<Content: View>: View {
    let title: String
    let canDismiss: Bool
    let onClose: () -> Void
    /// Only for a sheet with something to save.
    let onSave: (() -> Void)?
    let content: Content

    init(
        _ title: String,
        canDismiss: Bool = true,
        onClose: @escaping () -> Void,
        onSave: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.canDismiss = canDismiss
        self.onClose = onClose
        self.onSave = onSave
        self.content = content()
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader(title, backTitle: "Close", isBackDisabled: !canDismiss, onBack: onClose) {
                if let onSave {
                    HeaderPill("Save", isProminent: true, action: onSave)
                        .disabled(!canDismiss)
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)

            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    content
                }
                .padding(Space.s4)
            }
            .topScrollFade()
        }
        .font(Typeface.body)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
    }
}
