import SwiftUI
import TotalityCore
import TotalityUI

/// The tick box as a button, with room around it for a finger.
struct TickBox: View {
    let isDone: Bool
    let title: String
    var diameter: CGFloat = Space.s5
    var tint: ColorToken? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TickMark(isDone: isDone, diameter: diameter, tint: tint)
                .frame(width: Space.s6, height: Space.s6)
                .touchTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isDone ? "Mark \(title) as not done" : "Complete \(title)")
    }
}

/// Centres a small control on the first line of the text beside it, in a stack aligned to the first text
/// baseline, without making the row taller.
private struct OnFirstLine: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var halfCapHeight: CGFloat = 6

    func body(content: Content) -> some View {
        content
            .padding(.vertical, -Space.s2)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + halfCapHeight }
    }
}

extension View {
    func onFirstLine() -> some View { modifier(OnFirstLine()) }
}
