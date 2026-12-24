import SwiftUI

/// Several lines of plain writing in a raised box: a signature, a reply Ask drafted, a search before it's sent.
/// Longer writing with styles belongs in the Reader's editor.
public struct WritingBox: View {
    private let label: String
    @Binding private var text: String
    private let height: CGFloat
    private let isRaised: Bool

    /// `isRaised` is off where the page itself is the paper, as in a new email.
    public init(_ label: String, text: Binding<String>, height: CGFloat = Space.s8 * 2, isRaised: Bool = true) {
        self.label = label
        _text = text
        self.height = height
        self.isRaised = isRaised
    }

    public var body: some View {
        if isRaised { editor.raisedField(.block) } else { editor }
    }

    private var editor: some View {
        TextEditor(text: $text)
            .font(Typeface.body)
            .foregroundStyle(Theme.current.textPrimary.color)
            .scrollContentBackground(.hidden)
            .frame(minHeight: height)
            .accessibilityLabel(label)
    }
}
