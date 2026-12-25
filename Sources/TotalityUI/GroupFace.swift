import SwiftUI
import TotalityCore

/// A group in a byline or a list: its initials in a rounded square, since groups have no picture. A person's face is
/// round, so the two are never mistaken.
public struct GroupFace: View {
    private let name: String
    private let side: CGFloat

    public init(_ name: String, side: CGFloat = Metric.groupFace) {
        self.name = name
        self.side = side
    }

    public var body: some View {
        let theme = Theme.current
        Text(PublicProfile.initials(of: name))
            .font(side < Metric.groupFace ? Typeface.micro.weight(.semibold) : Typeface.callout.weight(.semibold))
            .foregroundStyle(theme.accentOn.color)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(Space.s1 / 2)
            .fixedIcon()
            .frame(width: side, height: side)
            .background(theme.accent.color, in: RoundedRectangle(cornerRadius: side * Metric.groupFaceCorner, style: .continuous))
            .accessibilityHidden(true)
    }
}
