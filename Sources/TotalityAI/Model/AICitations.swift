import Foundation
import TotalityCore

/// Finds the passages that speak to a question and keeps only answer lines a passage backs up.
enum AICitations {
    static let maxPassages = 6
    static let maxLines = 6
    static let maxPassageCharacters = 700

    /// Paragraphs of each source, with the Markdown `#` heading above each. A source given as parts, like
    /// chat messages, is one passage per part.
    static func passages(_ sources: [AskSource]) -> [AskPassage] {
        var result: [AskPassage] = []
        for (index, source) in sources.enumerated() {
            var heading: String?
            var paragraph = 0
            if let parts = source.parts {
                for (paragraph, part) in parts.enumerated() {
                    var text = AISecretRedactor.redact(part).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    if text.count > maxPassageCharacters { text = String(text.prefix(maxPassageCharacters)) + "…" }
                    result.append(AskPassage(source: index, paragraph: paragraph, heading: nil, text: text))
                }
                continue
            }
            let blocks = AISecretRedactor.redact(source.text).replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n\n")
                .flatMap { block -> [String] in
                    // A bullet list is one passage per bullet.
                    let lines = block.split(separator: "\n").map(String.init)
                    let bullets = lines.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") || $0.trimmingCharacters(in: .whitespaces).hasPrefix("* ") }
                    return bullets && lines.count > 1 ? lines : [block]
                }
            for raw in blocks {
                var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if text.hasPrefix("#") {
                    // The heading is the first line; a paragraph right under it is still a passage.
                    let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                    heading = lines[0].drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                    guard lines.count > 1 else { continue }
                    text = lines[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                }
                for prefix in ["- ", "* "] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
                if text.count > maxPassageCharacters { text = String(text.prefix(maxPassageCharacters)) + "…" }
                result.append(AskPassage(source: index, paragraph: paragraph, heading: heading, text: text))
                paragraph += 1
            }
        }
        return result
    }

    static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "before", "by", "do", "does", "for", "from", "how", "i", "in", "is",
        "it", "of", "on", "or", "our", "should", "the", "this", "to", "we", "what", "when", "where", "which", "who",
        "why", "will", "with", "you", "your", "need", "can", "there", "that", "they", "was", "were", "has", "have",
    ]

    static func terms(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }
            .map { stem(String($0)) }
            .filter { $0.count > 1 && !stopWords.contains($0) }
    }

    /// A light stem, so "proofs" finds "proof", "exporting" finds "export" and "scheduled" finds "schedule".
    /// A trailing e goes too, so every form of a word ending in e meets at one root.
    static func stem(_ word: String) -> String {
        var root = word
        for suffix in ["ing", "ed", "es", "s"] where word.count > suffix.count + 3 && word.hasSuffix(suffix) {
            root = String(word.dropLast(suffix.count))
            break
        }
        if root.count > 3, root.hasSuffix("e") { root.removeLast() }
        return root
    }

    /// The passages that share the most rare words with the question, best first.
    static func rank(_ question: String, in passages: [AskPassage]) -> [AskPassage] {
        let wanted = Set(terms(question))
        guard !wanted.isEmpty else { return [] }
        let documents = passages.map { Set(terms($0.text + " " + ($0.heading ?? ""))) }
        var frequency: [String: Int] = [:]
        for words in documents { for word in words where wanted.contains(word) { frequency[word, default: 0] += 1 } }
        let total = Double(max(passages.count, 1))
        let scored = zip(passages, documents).map { passage, words -> (AskPassage, Double) in
            let score = wanted.intersection(words).reduce(0.0) { sum, word in
                sum + log(1 + total / Double(frequency[word] ?? 1))
            }
            return (passage, score)
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(maxPassages).map(\.0)
    }

    /// The prompt for the model: numbered passages, and an instruction to cite one on every line.
    static func prompt(_ question: String, passages: [AskPassage], sources: [AskSource]) -> (system: String, user: String) {
        let system = """
        You answer only from the numbered passages. Write at most \(maxLines) short lines. End every line with the \
        number of the passage it comes from in square brackets, like [2]. If the passages don't answer the \
        question, write exactly: NOT FOUND
        """
        let numbered = passages.enumerated().map { index, passage in
            "[\(index + 1)] (\(AISecretRedactor.redact(sources[passage.source].title))) \(passage.text)"
        }.joined(separator: "\n")
        return (system, "Passages:\n\(numbered)\n\nQuestion: \(AISecretRedactor.redact(question))")
    }

    private static func claims(_ text: String) -> Set<String> {
        let lower = text.lowercased()
        let values = lower.matches(of: /[+-]?\d+(?:[.,:\/-]\d+)*(?:st|nd|rd|th|%|am|pm)?|\b(?:mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?|jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?|today|tomorrow|yesterday|noon|midnight|zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|hundred|thousand|million)\b/)
        let dates = lower.matches(of: /\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.? \d{1,2}\b|\b\d{1,2}(?::\d{2})? [ap]m\b/)
        return Set((values + dates).map { String($0.0) })
    }

    /// Keeps lines that cite a passage that shares words with them. A line without a citation, or whose
    /// citation shares nothing with it, is dropped rather than shown with a source it didn't come from.
    static func lines(from output: String, passages: [AskPassage]) -> [CitedAnswer.Line] {
        var result: [CitedAnswer.Line] = []
        for raw in output.split(separator: "\n") {
            var line = AISecretRedactor.redact(String(raw)).trimmingCharacters(in: .whitespaces)
            for prefix in ["- ", "* ", "• "] where line.hasPrefix(prefix) { line = String(line.dropFirst(prefix.count)) }
            guard let open = line.lastIndex(of: "["), let close = line.lastIndex(of: "]"), open < close,
                  let number = Int(line[line.index(after: open)..<close]), number > 0, passages.indices.contains(number - 1) else { continue }
            let text = line[..<open].trimmingCharacters(in: .whitespaces.union(.punctuationCharacters.subtracting(CharacterSet(charactersIn: ".!?"))))
            guard !text.isEmpty else { continue }
            let passage = passages[number - 1]
            guard claims(text).isSubset(of: claims(passage.text)), !Set(terms(text)).isDisjoint(with: Set(terms(passage.text + " " + (passage.heading ?? "")))) else { continue }
            result.append(CitedAnswer.Line(id: result.count, text: text, passage: passage))
            if result.count == maxLines { break }
        }
        return result
    }

    /// Without a usable model reply: each best passage's first sentence, cited to itself.
    static func extract(_ passages: [AskPassage]) -> [CitedAnswer.Line] {
        passages.prefix(3).enumerated().map { index, passage in
            var sentence: String?
            passage.text.enumerateSubstrings(in: passage.text.startIndex..., options: .bySentences) { substring, _, _, stop in
                sentence = substring
                stop = true
            }
            let text = (sentence ?? passage.text).trimmingCharacters(in: .whitespacesAndNewlines)
            return CitedAnswer.Line(id: index, text: text.isEmpty ? passage.text : text, passage: passage)
        }
    }
}
