import SwiftUI

/// The editorial title block shared by published articles and their preview.
public struct ArticleHeading: View {
    let title: String
    let subtitle: String?

    public init(title: String, subtitle: String?) {
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            Text(title)
                .font(.system(.largeTitle, design: .serif, weight: .bold))
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.title3)
                    .foregroundStyle(theme.accent.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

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
                    Color.clear.frame(height: Space.s1).accessibilityHidden(true)
                } else if ["---", "***", "___"].contains(text) {
                    Divider().padding(.vertical, 6)
                } else if text.hasPrefix("#") && text.drop(while: { $0 == "#" }).first == " " {
                    let depth = text.prefix(while: { $0 == "#" }).count
                    inline(String(text.dropFirst(depth + 1)))
                        .font(.system(depth == 1 ? .title2 : .title3, design: .serif, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                } else if text.hasPrefix("> ") {
                    inline(String(text.dropFirst(2)))
                        .italic()
                        .padding(.leading, Space.s4)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(Theme.current.accent.color)
                                .frame(width: 2)
                                .accessibilityHidden(true)
                        }
                } else if text.hasPrefix("- ") || text.hasPrefix("* ") || text.hasPrefix("+ ") {
                    inline("•  " + text.dropFirst(2))
                        .padding(.leading, 8)
                } else {
                    inline(line)
                }
            }
        }
        .font(.system(.body, design: .serif))
        .lineSpacing(6)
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
