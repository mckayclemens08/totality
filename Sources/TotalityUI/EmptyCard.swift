import SwiftUI

/// A screen with nothing in it yet, as on the glass canvas's empty boards: a glass card holding a soft
/// round icon, a Geist Serif title, one calm line, and the buttons that fill it.
public struct EmptyCard<Actions: View>: View {
    let systemImage: String
    let title: String
    let detail: String?
    let actions: Actions

    public init(_ title: String, systemImage: String, detail: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.actions = actions()
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            Image(systemName: systemImage)
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
                .frame(width: Space.s8, height: Space.s8)
                .background(theme.highlight.color.opacity(0.6), in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: Space.s8 * 4)
            }
            HStack(spacing: Space.s2) { actions }
                .padding(.top, Space.s1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.s6)
        .padding(.horizontal, Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

extension EmptyCard where Actions == EmptyView {
    public init(_ title: String, systemImage: String, detail: String? = nil) {
        self.init(title, systemImage: systemImage, detail: detail) { EmptyView() }
    }
}
