import SwiftUI
import TotalityUI

extension EnvironmentValues {
    /// Loads one library photo's thumbnail for a card. The app sets it, so Ask never touches Photos itself.
    @Entry public var askThumbnail: @MainActor @Sendable (String) async -> CGImage? = { _ in nil }
}

/// One photo on a send card. Left out, it dims and loses its tick.
struct AskPhotoPick: View {
    let id: String
    let isPicked: Bool
    let load: @MainActor @Sendable (String) async -> CGImage?
    @State private var image: CGImage?

    var body: some View {
        let theme = Theme.current
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").foregroundStyle(theme.textSecondary.color)
                }
            }
            .background(theme.textPrimary.color.opacity(Glass.chip))
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
            .opacity(isPicked ? 1 : 0.4)
            .overlay(alignment: .topTrailing) {
                if isPicked {
                    Image(systemName: "checkmark")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.accentOn.color)
                        .padding(Space.s1)
                        .background(theme.accent.color, in: Circle())
                        .padding(Space.s1)
                }
            }
            .contentShape(Rectangle())
            .task(id: id) { image = await load(id) }
    }
}
