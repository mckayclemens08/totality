import Foundation
import TotalityCore

/// Finds the passages that speak to a question and keeps only answer lines a passage backs up.
enum AICitations {
    static let maxPassages = 6
    static let maxLines = 6
    static let maxPassageCharacters = 700

    /// Paragraphs of each source, with the heading above each. Headings are Markdown `#` lines or short lines
    /// ending without a full stop that come right before a paragraph.
    static func passages(_ sources: [AskSource]) -> [AskPassage] {
        var result: [AskPassage] = []
        for (index, source) in sources.enumerated() {
            var heading: String?
            var paragraph = 0
            let blocks = source.text.replacingOccurrences(of: "\r\n", with: "\n")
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
                    heading = text.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                    continue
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

    /// A light stem, so "proofs" finds "proof" and "exporting" finds "export".
    static func stem(_ word: String) -> String {
        for suffix in ["ing", "ed", "es", "s"] where word.count > suffix.count + 3 && word.hasSuffix(suffix) {
            return String(word.dropLast(suffix.count))
        }
        return word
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
            "[\(index + 1)] (\(sources[passage.source].title)) \(passage.text)"
        }.joined(separator: "\n")
        return (system, "Passages:\n\(numbered)\n\nQuestion: \(question)")
    }

    /// Keeps lines that cite a passage that shares words with them. A line without a citation, or whose
    /// citation shares nothing with it, is dropped rather than shown with a source it didn't come from.
    static func lines(from output: String, passages: [AskPassage]) -> [CitedAnswer.Line] {
        var result: [CitedAnswer.Line] = []
        for raw in output.split(separator: "\n") {
            var line = raw.trimmingCharacters(in: .whitespaces)
            for prefix in ["- ", "* ", "• "] where line.hasPrefix(prefix) { line = String(line.dropFirst(prefix.count)) }
            guard let open = line.lastIndex(of: "["), let close = line.lastIndex(of: "]"), open < close,
                  let number = Int(line[line.index(after: open)..<close]), passages.indices.contains(number - 1) else { continue }
            let text = line[..<open].trimmingCharacters(in: .whitespaces.union(.punctuationCharacters.subtracting(CharacterSet(charactersIn: ".!?"))))
            guard !text.isEmpty else { continue }
            let passage = passages[number - 1]
            guard !Set(terms(text)).isDisjoint(with: Set(terms(passage.text + " " + (passage.heading ?? "")))) else { continue }
            result.append(CitedAnswer.Line(id: result.count, text: text, passage: passage))
            if result.count == maxLines { break }
        }
        return result
    }

    /// Without a usable model reply: each best passage's first sentence, cited to itself.
    static func extract(_ passages: [AskPassage]) -> [CitedAnswer.Line] {
        passages.prefix(3).enumerated().map { index, passage in
            let sentence = passage.text.split(omittingEmptySubsequences: true) { ".!?".contains($0) }.first.map(String.init) ?? passage.text
            let ending = passage.text.dropFirst(sentence.count).first.map(String.init) ?? ""
            return CitedAnswer.Line(id: index, text: sentence.trimmingCharacters(in: .whitespaces) + ending, passage: passage)
        }
    }
}
