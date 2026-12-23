import SwiftUI

/// An icon beside its words, wherever it's shown. A plain `Label` inside a `List` lines its icon up with a
/// column for the whole list, which leaves a wide gap before the words.
public struct SnugLabel: LabelStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s1 + Space.s1 / 2) {
            configuration.icon
            configuration.title
        }
    }
}

extension LabelStyle where Self == SnugLabel {
    public static var snug: SnugLabel { SnugLabel() }
}

/// Rows of actions one above another in a card: every icon takes the same width, so their words line up.
public struct RowLabel: LabelStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
            IconColumn { configuration.icon }
            configuration.title
        }
    }
}

/// The width every icon in a list takes. It grows with the text, so a large icon never reaches its words.
private struct IconColumn<Icon: View>: View {
    @ScaledMetric private var width = Space.s5
    @ViewBuilder let icon: Icon

    var body: some View { icon.frame(minWidth: width) }
}
