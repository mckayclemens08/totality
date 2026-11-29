import SwiftUI

/// Renders article Markdown as native text. Links use the app's URL environment.
public struct ArticleMarkdown: View {
    let source: String

    public init(_ source: String) {
        self.source = source
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(source.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, line in
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.isEmpty {
                    Spacer(minLength: 6)
                } else if ["---", "***", "___"].contains(text) {
                    Divider().padding(.vertical, 6)
                } else if text.hasPrefix("#") && text.drop(while: { $0 == "#" }).first == " " {
                    let depth = text.prefix(while: { $0 == "#" }).count
                    inline(String(text.dropFirst(depth + 1)))
                        .font((depth == 1 ? Font.title2 : .title3).weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                } else if text.hasPrefix("> ") {
                    inline(String(text.dropFirst(2)))
                        .italic()
                        .padding(.leading, 14)
                } else if text.hasPrefix("- ") || text.hasPrefix("* ") || text.hasPrefix("+ ") {
                    inline("•  " + text.dropFirst(2))
                        .padding(.leading, 8)
                } else {
                    inline(line)
                }
            }
        }
        .font(.system(.body, design: .serif))
        .lineSpacing(5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func inline(_ value: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var text = try? AttributedString(markdown: value, options: options) else { return Text(value) }
        for run in text.runs {
            if let link = run.link, !["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                text[run.range].link = nil
            }
        }
        return Text(text)
    }
}
