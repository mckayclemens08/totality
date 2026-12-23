import SwiftUI

/// Room for a finger around a small control: at least `Metric.headerButton` each way, centred on what's
/// drawn. It changes where a tap lands and nothing else, so the control and its neighbours stay put.
public struct TouchTarget: Shape {
    /// The gap to the next control in a row. The target grows sideways only as far as the middle of it, so
    /// two neighbours never claim the same spot.
    private let gap: CGFloat?

    public init(gap: CGFloat? = nil) {
        self.gap = gap
    }

    public func path(in rect: CGRect) -> Path {
        let room = Metric.headerButton
        let sides = min(max(0, (room - rect.width) / 2), gap.map { $0 / 2 } ?? .infinity)
        let ends = max(0, (room - rect.height) / 2)
        return Path(rect.insetBy(dx: -sides, dy: -ends))
    }
}

extension View {
    /// Goes inside a button's or menu's label, last.
    public func touchTarget(gap: CGFloat? = nil) -> some View {
        contentShape(TouchTarget(gap: gap))
    }
}

/// For a button that's only words or a small symbol: it presses like every other control, and answers to a
/// finger's width around what's drawn.
public struct TextPress: ButtonStyle {
    private let gap: CGFloat?

    /// `gap` is the space to the next button in the same row.
    public init(gap: CGFloat? = nil) {
        self.gap = gap
    }

    public func makeBody(configuration: Configuration) -> some View {
        SoftPress().makeBody(configuration: configuration).contentShape(TouchTarget(gap: gap))
    }
}
