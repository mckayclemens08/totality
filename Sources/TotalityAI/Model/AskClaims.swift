import Foundation
import TotalityCore

/// Part of an answer and the thing it came from. No source means the words are Ask's own.
public struct AskClaim: Codable, Sendable, Equatable {
    public struct Source: Codable, Sendable, Equatable {
        public let module: ModuleID
        public let title: String
        /// The item itself. Without one the row opens its part of the app.
        public let hit: SearchHit?
        /// "Page 3", for words from a PDF.
        var page: String? = nil
    }

    public let text: String
    public let source: Source?
}

/// Matches each sentence of an answer to the one item that says it. Never a guess: a number or day the item
/// doesn't have, too few shared words, or two items that fit as well all mean no source.
enum AskClaims {
    static func match(_ answer: String, items: [AIContextItem]) -> [AskClaim] {
        let documents = items.map { item -> (words: Set<String>, values: Set<String>, source: AskClaim.Source) in
            var text = [item.title, item.detail, item.body].joined(separator: " ")
            if let date = item.date {
                text += " " + date.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())
                text += " " + date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            }
            return (Set(AICitations.terms(text)), AICitations.claims(text),
                    AskClaim.Source(module: item.module, title: AISecretRedactor.redact(item.title), hit: item.reference,
                                    page: page(item)))
        }
        var result: [AskClaim] = []
        var leadIn = ""
        func add(_ text: String, _ source: AskClaim.Source?) {
            let text = leadIn + text
            leadIn = ""
            if let last = result.last, last.source == source {
                result[result.count - 1] = AskClaim(text: last.text + "\n" + text, source: source)
            } else {
                result.append(AskClaim(text: text, source: source))
            }
        }
        for sentence in sentences(answer) {
            // "Here's your day:" says nothing by itself.
            if sentence.hasSuffix(":") {
                leadIn += sentence + "\n"
                continue
            }
            let words = Set(AICitations.terms(sentence))
            let values = AICitations.claims(sentence)
            let scored = documents.compactMap { document -> (Int, AskClaim.Source)? in
                let shared = words.intersection(document.words).count
                guard values.isSubset(of: document.values), shared >= 2, shared * 5 >= words.count * 3 else { return nil }
                return (shared, document.source)
            }
            let best = scored.map(\.0).max()
            let winners = scored.filter { $0.0 == best }.map(\.1)
            add(sentence, winners.allSatisfy { $0 == winners.first } ? winners.first : nil)
        }
        if !leadIn.isEmpty { add("", nil) }
        return result
    }

    /// The Reader starts a PDF's words with the page they're from.
    static func page(_ item: AIContextItem) -> String? {
        guard item.module == .reader, let line = item.body.split(separator: "\n").first,
              line.wholeMatch(of: /Page [0-9]+/) != nil else { return nil }
        return String(line)
    }

    static func sentences(_ text: String) -> [String] {
        text.split(separator: "\n").flatMap { line -> [String] in
            let line = String(line)
            var parts: [String] = []
            line.enumerateSubstrings(in: line.startIndex..., options: .bySentences) { part, _, _, _ in
                if let part = part?.trimmingCharacters(in: .whitespaces), !part.isEmpty { parts.append(part) }
            }
            return parts
        }
    }
}
