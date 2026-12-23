import SwiftUI
import TotalityCore

/// Notes and snippets written in Markdown, shown styled instead of with raw `**` and `[]()`.
/// Only web and mail links stay tappable (walkthrough 2026-12-13: event notes showed raw Markdown).
public enum InlineMarkdown {
    public static func text(_ value: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let lines = value.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.drop { $0 == " " }
            for marker in ["- ", "* ", "+ "] where trimmed.hasPrefix(marker) {
                return String(line.prefix(line.count - trimmed.count)) + "•  " + trimmed.dropFirst(2)
            }
            if let heading = headingText(trimmed) { return heading }
            return line
        }
        let joined = lines.joined(separator: "\n")
        guard var text = try? AttributedString(markdown: joined, options: options) else { return Text(value) }
        for run in text.runs {
            if let link = run.link, !["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? ""), Mention(url: link) == nil {
                text[run.range].link = nil
            }
        }
        return Text(text.underliningLinks())
    }

    /// "## Title" → "Title". Only real headings (one to six # then a space), so "#thesis" stays a hashtag.
    static func headingText(_ line: Substring) -> String? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return String(line.dropFirst(hashes).drop { $0 == " " })
    }

    /// The words alone, for one-line snippets: no `**`, `#`, list markers or link addresses.
    public static func plain(_ value: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let cleaned = value.components(separatedBy: "\n").map { line -> String in
            var trimmed = Substring(line).drop { $0 == " " }
            if let heading = headingText(trimmed) { trimmed = Substring(heading) }
            for marker in ["- ", "* ", "+ ", "> "] where trimmed.hasPrefix(marker) { trimmed = trimmed.dropFirst(2) }
            return String(trimmed)
        }.joined(separator: "\n")
        guard let text = try? AttributedString(markdown: cleaned, options: options) else { return value }
        return String(text.characters)
    }
}
