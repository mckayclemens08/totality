import Foundation
import SwiftUI
import TotalityUI

/// Drafts remain editable on older phones. MailWriter renders these marks at send time.
enum MailStyle: String, CaseIterable {
    case bold, italic, bullets, checklist, link, quote

    var symbol: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .bullets: "list.bullet"
        case .checklist: "checklist"
        case .link: "link"
        case .quote: "text.quote"
        }
    }

    func marked(_ words: String, address: String = "") -> String {
        words.components(separatedBy: "\n").map { line in
            switch self {
            case .bold: "**\(line)**"
            case .italic: "*\(line)*"
            case .bullets: "- \(line)"
            case .checklist: "- ☐ \(line)"
            case .quote: "> \(line)"
            case .link: "[\(line.isEmpty ? address : line)](\(address))"
            }
        }.joined(separator: "\n")
    }

    static func address(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = value.contains("://") ? value : "https://" + value
        guard !full.contains(where: \.isWhitespace), !full.contains(")"),
              let url = URL(string: full), let host = url.host, host.contains("."),
              let scheme = url.scheme, ["http", "https"].contains(scheme) else { return nil }
        return url.absoluteString
    }
}

#if os(iOS)
import UIKit

struct MailBodyEditor: View {
    @Binding var text: String
    let height: CGFloat
    let focus: FocusState<MailComposeView.Focus?>.Binding
    let editor: MailTextCoordinator
    @Binding var preview: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            MailTextView(text: $text, editor: editor, focus: focus)
                .frame(height: height)
                .opacity(preview ? 0 : 1)
                .allowsHitTesting(!preview)
                .accessibilityHidden(preview)
            if preview {
                Text(formattedPreview)
                    .lineSpacing(Space.s1)
                    .onTapGesture { preview = false; editor.view?.becomeFirstResponder() }
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.openURL, OpenURLAction { _ in .discarded })
            }
        }
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Write your message").font(Typeface.body)
                        .foregroundStyle(Theme.current.textTertiary.color)
                        .padding(.leading, Space.s1).padding(.top, Space.s2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    private var formattedPreview: AttributedString {
        let lines = text.components(separatedBy: "\n").map { line in
            if line.hasPrefix("- ") { return "• " + String(line.dropFirst(2)) }
            if line.hasPrefix("> ") { return "“" + String(line.dropFirst(2)) + "”" }
            return line
        }
        let body = lines.joined(separator: "\n")
        var result = (try? AttributedString(markdown: body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(body)
        if let marker = result.range(of: "\n-- \n") {
            var signature = AttributedString(result[marker.upperBound...])
            signature.foregroundColor = Theme.current.textSecondary.color
            result = AttributedString(result[..<marker.lowerBound]) + AttributedString("\n") + signature
        }
        return result
    }

}

struct MailFormatBar<Extras: View>: View {
    let editor: MailTextCoordinator
    @Binding var preview: Bool
    let extras: () -> Extras
    @State private var pending: MailStyle?
    @State private var words = ""
    @State private var address = ""
    @State private var asking = false

    var body: some View {
        HStack(spacing: 0) {
            extras().frame(maxWidth: .infinity)

            tool(preview ? "Edit message" : "Preview formatting", "textformat") {
                if preview { editor.view?.becomeFirstResponder() }
                else { editor.view?.resignFirstResponder() }
                preview.toggle()
            }
            editingTools
        }
        .padding(.horizontal, Space.s2)
        .neumorphic(.raised, in: Capsule())
        .alert(pending?.rawValue.capitalized ?? "Format", isPresented: $asking) {
            TextField("Text", text: $words)
            if pending == .link {
                TextField("Web address", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            }
            Button("Add") {
                if let pending { editor.apply(pending, words: words, address: MailStyle.address(address) ?? "") }
            }
            .disabled(pending == .link ? MailStyle.address(address) == nil : words.isEmpty)
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var editingTools: some View {
        ForEach(MailStyle.allCases, id: \.rawValue) { style in
            tool(style.rawValue.capitalized, style.symbol) {
                preview = false
                words = editor.selection
                address = ""
                pending = style
                if words.isEmpty || style == .link { asking = true }
                else { editor.apply(style, words: words) }
            }
        }
    }

    private func tool(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Typeface.body)
                .frame(maxWidth: .infinity, minHeight: Space.s7)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress()).accessibilityLabel(title)
    }
}

@MainActor
final class MailTextCoordinator: NSObject, UITextViewDelegate {
    weak var view: UITextView?
    var changed: ((String) -> Void)?
    var focused: ((Bool) -> Void)?

    var selection: String {
        guard let view, let range = view.selectedTextRange else { return "" }
        return view.text(in: range) ?? ""
    }

    func apply(_ style: MailStyle, words: String, address: String = "") {
        guard let view else { return }
        var replacement = style.marked(words, address: address)
        let start = view.selectedRange.location
        if [.bullets, .checklist, .quote].contains(style), start > 0, start <= view.text.utf16.count,
           (view.text as NSString).character(at: start - 1) != 10 {
            replacement = "\n" + replacement
        }
        view.insertText(replacement)
        changed?(view.text)
    }

    func textViewDidChange(_ textView: UITextView) { changed?(textView.text) }
    func textViewDidBeginEditing(_ textView: UITextView) { focused?(true) }
    func textViewDidEndEditing(_ textView: UITextView) { focused?(false) }
}

private struct MailTextView: UIViewRepresentable {
    @Binding var text: String
    let editor: MailTextCoordinator
    let focus: FocusState<MailComposeView.Focus?>.Binding

    func makeCoordinator() -> MailTextCoordinator { editor }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = editor
        editor.view = view
        view.backgroundColor = .clear
        view.adjustsFontForContentSizeCategory = true
        view.font = UIFont.preferredFont(forTextStyle: .body)
        view.accessibilityLabel = "Message"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        editor.changed = { [binding = $text] in binding.wrappedValue = $0 }
        editor.focused = { [focus] active in
            if active { focus.wrappedValue = .body }
            else if focus.wrappedValue == .body { focus.wrappedValue = nil }
        }
        view.textColor = UIColor(Theme.current.textPrimary.color)
        if view.text != text { view.text = text }
    }
}
#endif
