import SwiftUI

/// One row in a group: its name, its current value, and a chevron.
public struct SettingsRow: View {
    private let title: String
    private let value: String?
    private let hasChevron: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(_ title: String, value: String? = nil, hasChevron: Bool = true) {
        self.title = title
        self.value = value
        self.hasChevron = hasChevron
    }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s1))
                : AnyLayout(HStackLayout(spacing: Space.s3))
            layout {
                Text(title)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textPrimary.color)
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
