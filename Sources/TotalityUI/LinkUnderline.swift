import Foundation
import SwiftUI
import TotalityCore

extension AttributedString {
    /// Each `@name` made a link to that person, for words that are saved as they were typed, such as a post.
    public func linkingPeople() -> AttributedString {
        var text = self
        var start = text.startIndex
        for segment in MentionText.parse(String(characters)) {
            guard case .mention(let mention) = segment else {
                if case .text(let words) = segment { start = text.characters.index(start, offsetBy: words.count) }
                continue
            }
            // Only a person's mention is as long as it looks.
            guard case .person = mention else { break }
            let end = text.characters.index(start, offsetBy: mention.shown.count)
            text[start..<end].link = mention.url
            start = end
        }
        return text
    }

    /// Addresses written in plain words, made tappable and underlined. `webOnly` leaves out mail addresses, phone
    /// numbers and maps. A mention keeps its own link.
    public func linkingAddresses(webOnly: Bool = false) -> AttributedString {
        let words = String(characters)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return self }
        var text = self
        for match in detector.matches(in: words, range: NSRange(words.startIndex..., in: words)) {
            guard let url = match.url, let kind = ContentLink.destination(for: url), kind == .web || !webOnly,
                  let found = Range(match.range, in: words), let range = Range(found, in: text),
                  !text[range].runs.contains(where: { $0.link.flatMap(Mention.init(url:)) != nil }) else { continue }
            text[range].link = url
        }
        return text.underliningLinks()
    }

    /// Web and mail links underlined. The accent is the text colour itself, so without a line a link looks like
    /// any other words. Mentions and #tags already show what they are.
    public func underliningLinks() -> AttributedString {
        var text = self
        for run in text.runs {
            guard let link = run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? ""), Mention(url: link) == nil else { continue }
            text[run.range].underlineStyle = .single
        }
        return text
    }
}
