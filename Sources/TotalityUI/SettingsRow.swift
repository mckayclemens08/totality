import SwiftUI

/// One row in a group: its name, its current value, and a chevron.
public struct SettingsRow: View {
    private let title: String
    private let value: String?
    private let detail: String?
    private let systemImage: String?
    private let iconColor: Color?
    private let hasChevron: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(_ title: String, detail: String? = nil, value: String? = nil, systemImage: String? = nil, iconColor: Color? = nil, hasChevron: Bool = true) {
        self.title = title
        self.value = value
        self.detail = detail
        self.systemImage = systemImage
        self.iconColor = iconColor
        self.hasChevron = hasChevron
    }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(iconColor ?? theme.textSecondary.color)
                    .frame(width: 24, alignment: .center)
                    .fixedIcon()
                    .accessibilityHidden(true)
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s1))
                : AnyLayout(HStackLayout(spacing: Space.s3))
            layout {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                    if let detail {
                        Text(detail)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s2) }
                if let value {
                    Text(value)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hasChevron { Chevron() }
        }
        .padding(.vertical, Space.s2)
        .frame(minHeight: Metric.headerButton)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The small arrow at the end of a row that opens another screen.
public struct Chevron: View {
    public init() {}

    public var body: some View {
        Image(systemName: "chevron.right")
            .font(Typeface.caption.weight(.semibold))
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityHidden(true)
    }
}
