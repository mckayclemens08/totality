import SwiftUI
import TotalityUI

struct PhotoSheetLayout<Content: View>: View {
    let title: String
    let canDismiss: Bool
    let onClose: () -> Void
    /// Only for a sheet with something to save.
    let onSave: (() -> Void)?
    /// The sheet rises only as far as its content needs.
    let fits: Bool
    let content: Content

    init(
        _ title: String,
        canDismiss: Bool = true,
        onClose: @escaping () -> Void,
        onSave: (() -> Void)? = nil,
        fits: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.canDismiss = canDismiss
        self.onClose = onClose
        self.onSave = onSave
        self.fits = fits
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
            .headerTop()

            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    content
                }
                .padding(Space.s4)
                .modifier(Fits(isOn: fits))
            }
            .topScrollFade()
        }
        .font(Typeface.body)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
    }
}

private struct Fits: ViewModifier {
    let isOn: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isOn { content.fitsSheet() } else { content }
    }
}
