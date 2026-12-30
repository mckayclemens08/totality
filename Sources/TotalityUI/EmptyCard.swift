import SwiftUI

/// A centered glass card for an empty screen, with room for the actions that can fill it.
public struct EmptyCard<Actions: View>: View {
    private let systemImage: String
    private let title: String
    private let detail: String?
    private let actions: Actions
    private let alignment: HorizontalAlignment
    private var verticalPadding: CGFloat?
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(_ title: String, systemImage: String, detail: String? = nil, verticalPadding: CGFloat? = nil, @ViewBuilder actions: () -> Actions) {
        self.init(title, systemImage: systemImage, detail: detail, alignment: .center, actions: actions)
        self.verticalPadding = verticalPadding
    }

    fileprivate init(
        _ title: String, systemImage: String, detail: String?, alignment: HorizontalAlignment,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.alignment = alignment
        self.actions = actions()
    }

    public var body: some View {
        let theme = Theme.current
        let isCentered = alignment == .center
        VStack(alignment: alignment, spacing: Space.s3) {
            Image(systemName: systemImage)
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
                .fixedIcon()
                .frame(width: Space.s8, height: Space.s8)
                .background(theme.textPrimary.color.opacity(Glass.chip), in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: isCentered ? Space.s8 * 4 : .infinity, alignment: isCentered ? .center : .leading)
            }
            if Actions.self != EmptyView.self {
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: alignment, spacing: Space.s2) { actions }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: Space.s2) { actions }
                            VStack(alignment: alignment, spacing: Space.s2) { actions }
                        }
                    }
                }
                .padding(.top, Space.s2)
            }
        }
        .multilineTextAlignment(isCentered ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: isCentered ? .center : .leading)
        .padding(.vertical, verticalPadding ?? (isCentered ? Space.s6 + Space.s2 : Space.s5))
        .padding(.horizontal, Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

extension EmptyCard where Actions == EmptyView {
    public init(_ title: String, systemImage: String, detail: String? = nil) {
        self.init(title, systemImage: systemImage, detail: detail) { EmptyView() }
    }
}

/// A leading-aligned state card for a problem that prevents a screen from opening.
public struct ProblemCard<Actions: View>: View {
    private let content: EmptyCard<Actions>

    public init(_ title: String, systemImage: String, detail: String, @ViewBuilder actions: () -> Actions) {
        content = EmptyCard(title, systemImage: systemImage, detail: detail, alignment: .leading, actions: actions)
    }

    public var body: some View { content }
}

extension ProblemCard where Actions == EmptyView {
    public init(_ title: String, systemImage: String, detail: String) {
        self.init(title, systemImage: systemImage, detail: detail) { EmptyView() }
    }
}
