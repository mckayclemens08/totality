import SwiftUI
import TotalityUI

/// What choosing words in reading text offers.
struct PassageActions {
    var highlight: (NSRange) -> Void
    var note: (NSRange) -> Void
    var addToTasks: ((String) -> Void)?
    var ask: ((String) -> Void)?
}

/// A highlight or note over part of one block, in that block's own UTF-16 units.
struct TextSpan: Equatable {
    var range: NSRange
    var color: ReaderMark.Color

    /// The marks held to words, where they are in the whole text now. One whose words are gone has no place.
    static func placed(_ marks: [ReaderMarks.Version], in text: String) -> [TextSpan] {
        marks.compactMap { version in
            guard version.mark.parent == nil, let range = version.mark.anchor?.locate(in: text) else { return nil }
            return TextSpan(range: range, color: version.mark.color)
        }
    }

    /// The parts of `spans` that fall in a block of `length` starting at `offset`.
    static func within(_ spans: [TextSpan], offset: Int, length: Int) -> [TextSpan] {
        spans.compactMap { span in
            let part = NSIntersectionRange(span.range, NSRange(location: offset, length: length))
            guard part.length > 0 else { return nil }
            return TextSpan(range: NSRange(location: part.location - offset, length: part.length), color: span.color)
        }
    }
}

#if os(iOS)
/// Reading text whose selection menu offers Highlight, Note, Add to Tasks, Ask and Copy.
struct MarkedText: UIViewRepresentable {
    let text: String
    let isHeading: Bool
    let scale: Double
    let lineSpacing: Double
    let spans: [TextSpan]
    let actions: PassageActions

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.actions = actions
        let size = isHeading ? 24 : Typeface.readingSize * scale
        let base = UIFont(name: "GeistSerif-Regular", size: size) ?? .systemFont(ofSize: size)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        let styled = NSMutableAttributedString(string: text, attributes: [
            .font: UIFontMetrics(forTextStyle: isHeading ? .title2 : .body).scaledFont(for: base),
            .foregroundColor: Theme.current.textPrimary.platformColor,
            .paragraphStyle: style,
        ])
        for span in spans where NSMaxRange(span.range) <= styled.length {
            styled.addAttribute(.backgroundColor, value: PDFMarks.token(span.color, kind: .highlight).platformColor, range: span.range)
            // Highlights keep their light colours in dark mode, so their words are dark there too.
            styled.addAttribute(.foregroundColor, value: pdfHighlightTheme.textPrimary.platformColor, range: span.range)
        }
        if view.attributedText != styled { view.attributedText = styled }
        view.accessibilityTraits = isHeading ? .header : .staticText
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < .infinity else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var actions: PassageActions?

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let actions, range.length > 0, let whole = textView.text else { return nil }
            let words = (whole as NSString).substring(with: range)
            var ours = [
                UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { _ in actions.highlight(range) },
                UIAction(title: "Note", image: UIImage(systemName: "note.text")) { _ in actions.note(range) },
            ]
            if let add = actions.addToTasks {
                ours.append(UIAction(title: "Add to Tasks", image: UIImage(systemName: "checkmark.circle")) { _ in add(words) })
            }
            if let ask = actions.ask {
                ours.append(UIAction(title: "Ask Totality", image: UIImage(systemName: "sparkles")) { _ in ask(words) })
            }
            // Copy is among the system's own.
            return UIMenu(children: ours + suggestedActions)
        }
    }
}
#endif
