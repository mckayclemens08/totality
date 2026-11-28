import Foundation
import NaturalLanguage

/// Text cut into sentences to speak. Offsets are UTF-16, so they survive storage as plain integers.
public struct ListenScript: Sendable, Equatable {
    public struct Sentence: Sendable, Equatable {
        public let text: String
        public let offset: Int
        /// The sentence as the document has it. `text` tidies this up to be spoken.
        let raw: String
        /// Something was skipped just before it, a heading or a page's running head, so a short pause
        /// stands in for it.
        public internal(set) var pauseBefore = false

        var rawLength: Int {
            raw.utf16.count
        }

        /// Where each unit of `text` sits in `raw`. Tidying only drops characters, so each is found in order.
        fileprivate var rawOffsets: [Int] {
            let units = Array(raw.utf16)
            var place = 0
            return text.utf16.map { unit in
                guard unit != Self.space else { return place }
                while place < units.count, units[place] != unit { place += 1 }
                place += 1
                return place - 1
            }
        }

        fileprivate static let space = " ".utf16.first!
    }

    /// Long unpunctuated runs, common in PDFs, are cut so one utterance never runs for minutes.
    static let maxSentenceLength = 600

    public let sentences: [Sentence]
    public let length: Int
    /// Sentence indices where each paragraph begins.
    public let paragraphStarts: [Int]
    /// Sentence indices where each chapter or major section heading begins.
    public let chapterStarts: [Int]
    /// Tells two scripts of a long document apart without comparing every sentence. It only means
    /// something while the app runs, so it's never stored.
    public let fingerprint: Int

    /// Stands in for a hyphen and line break that came out of a word, so offsets stay the same.
    private static let joined: Character = "\u{2060}"
    /// A line this long ran out of page. A shorter one is more likely a heading or a table row.
    private static let wrappedLine = 40
    /// These end with a full stop but don't end a sentence, though the tokenizer often thinks they do.
    private static let abbreviations: Set<String> = [
        "st", "dr", "mr", "mrs", "ms", "prof", "fig", "figs", "vol", "vols", "pp", "p", "ed", "eds", "vs", "mt",
        "gen", "col", "capt", "sgt", "rev", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct",
        "nov", "dec",
    ]

    /// `skipping` is parts of the text that aren't read: headings, and a PDF's running heads, feet and
    /// page numbers. They're blanked out before the text is cut up, so every offset still points into
    /// `text`, and the highlight stays on the words being spoken.
    public init(text: String, skipping: [Range<Int>] = []) {
        let flowing = Self.unwrapped(Self.blanked(text, skipping))
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = flowing
        var ranges: [Range<String.Index>] = []
        tokenizer.enumerateTokens(in: flowing.startIndex..<flowing.endIndex) { range, _ in
            if let last = ranges.last, Self.carriesOn(flowing[last]) {
                ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
            } else {
                ranges.append(range)
            }
            return true
        }
        var sentences = ranges.flatMap { Self.pieces(of: flowing, in: $0) }
        let skipped = skipping.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        var chapterPausedIndices: Set<Int> = []
        if !skipped.isEmpty {
            let skippedText = text as NSString
            let skippedShapes = skipped.reduce(into: [String: Int]()) { counts, range in
                let lower = max(0, min(skippedText.length, range.lowerBound))
                let upper = max(lower, min(skippedText.length, range.upperBound))
                let snippet = skippedText.substring(with: NSRange(location: lower, length: upper - lower))
                let shape = Self.skippedShape(snippet)
                if !shape.isEmpty { counts[shape, default: 0] += 1 }
            }
            var next = 0
            for index in sentences.indices {
                let start = index > 0 ? sentences[index - 1].offset + sentences[index - 1].rawLength : 0
                while next < skipped.count, skipped[next].upperBound <= start { next += 1 }
                var matchedHeading = false
                var sawSkip = false
                var probe = next
                while probe < skipped.count, skipped[probe].lowerBound < sentences[index].offset {
                    if skipped[probe].lowerBound >= (index > 0 ? start : 0) {
                        sawSkip = true
                        let lower = max(0, min(skippedText.length, skipped[probe].lowerBound))
                        let upper = max(lower, min(skippedText.length, skipped[probe].upperBound))
                        let snippet = skippedText.substring(with: NSRange(location: lower, length: upper - lower))
                        if Self.isLikelyHeadingSkip(snippet, shapeCounts: skippedShapes) {
                            matchedHeading = true
                        }
                    }
                    probe += 1
                }
                sentences[index].pauseBefore = sawSkip
                if matchedHeading { chapterPausedIndices.insert(index) }
            }
        }
        self.sentences = sentences
        self.length = text.utf16.count
        self.paragraphStarts = Self.computeParagraphStarts(sentences: sentences, flowing: flowing, originalText: text)
        self.chapterStarts = Self.computeChapterStarts(sentences: sentences, flowing: flowing, chapterPaused: chapterPausedIndices)
        var hasher = Hasher()
        hasher.combine(text)
        for range in skipped {
            hasher.combine(range.lowerBound)
            hasher.combine(range.upperBound)
        }
        self.fingerprint = hasher.finalize()
    }

    private static func skippedShape(_ text: String) -> String {
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        return String(normalized.map { $0.isNumber ? "#" : $0 })
    }

    private static func isLikelyHeadingSkip(_ snippet: String, shapeCounts: [String: Int]) -> Bool {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ListenSkips.isPageNumber(trimmed) else { return false }
        let shape = skippedShape(trimmed)
        // Repeating page furniture (headers/footers) repeats on 3+ pages; real chapter headings are distinct.
        return (shapeCounts[shape] ?? 0) < 3
    }

    private static func computeParagraphStarts(sentences: [Sentence], flowing: String, originalText: String) -> [Int] {
        guard !sentences.isEmpty else { return [] }
        let units = Array(flowing.utf16)
        let newline = "\n".utf16.first!
        let usesBlankLines = originalText.contains("\n\n") || originalText.contains("\r\n\r\n")
        var starts = [0]
        for index in 1..<sentences.count {
            if sentences[index].pauseBefore {
                starts.append(index)
                continue
            }
            let prevEnd = max(0, min(units.count, sentences[index - 1].offset + sentences[index - 1].rawLength))
            let curStart = max(prevEnd, min(units.count, sentences[index].offset))
            var newlineCount = 0
            for pos in prevEnd..<curStart where units[pos] == newline {
                newlineCount += 1
            }
            if newlineCount >= 2 {
                starts.append(index)
            } else if newlineCount == 1 {
                let prevLineLength = sentences[index - 1].raw.split(separator: "\n").last?.count ?? 0
                if !usesBlankLines || prevLineLength < 50 {
                    starts.append(index)
                }
            }
        }
        return starts
    }

    private static func computeChapterStarts(sentences: [Sentence], flowing: String, chapterPaused: Set<Int>) -> [Int] {
        guard !sentences.isEmpty else { return [] }
        var starts = Set(chapterPaused)
        let units = Array(flowing.utf16)
        let newline = "\n".utf16.first!
        for index in sentences.indices {
            if starts.contains(index) { continue }
            let sentence = sentences[index]
            let prevEnd = index > 0 ? max(0, min(units.count, sentences[index - 1].offset + sentences[index - 1].rawLength)) : 0
            let curStart = max(prevEnd, min(units.count, sentence.offset))
            let afterBreak = index == 0 || units[prevEnd..<curStart].contains(newline)
            let nextOffset = sentence.offset + sentence.rawLength
            let hasBreakAfter = nextOffset >= units.count || units[nextOffset..<min(units.count, nextOffset + 2)].contains(newline)
            if afterBreak && hasBreakAfter && isHeadingSentence(sentence.text) {
                starts.insert(index)
            }
        }
        return starts.sorted()
    }

    private static func isHeadingSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return false }
        let lowered = trimmed.lowercased()
        let prefixes = ["chapter ", "part ", "book ", "section ", "prologue", "epilogue", "introduction", "appendix "]
        if prefixes.contains(where: { lowered.hasPrefix($0) || lowered == $0.trimmingCharacters(in: .whitespaces) }) {
            return true
        }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if words.count >= 2 && words.count <= 8 && trimmed.contains(where: \.isLetter) && !trimmed.contains(where: \.isLowercase) {
            return true
        }
        return false
    }

    /// The text with the skipped parts turned into line breaks, one for each UTF-16 unit, so it's the
    /// same length and every offset still means the same place.
    static func blanked(_ text: String, _ skipping: [Range<Int>]) -> String {
        guard !skipping.isEmpty else { return text }
        var units = Array(text.utf16)
        let newline = "\n".utf16.first!
        for range in skipping {
            let lower = max(0, min(units.count, range.lowerBound))
            let upper = max(lower, min(units.count, range.upperBound))
            for index in lower..<upper { units[index] = newline }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// PDFs break lines wherever the page ran out, and the tokenizer takes each break for the end of a
    /// sentence. The result is the same length as the text, so offsets still point into the original.
    static func unwrapped(_ text: String) -> String {
        // Lines are looked at where they sit, not copied and tidied, because a book has tens of thousands.
        let lines = text.replacingOccurrences(of: "\r", with: " ").split(separator: "\n", omittingEmptySubsequences: false)
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for index in lines.indices {
            let line = lines[index]
            guard index + 1 < lines.count else {
                result += line
                break
            }
            let next = lines[index + 1]
            if splitsWord(line, next) {
                result += line.dropLast(hyphenAndSpaces(line))
                result += String(repeating: joined, count: hyphenAndSpaces(line) + 1)
            } else {
                result += line
                result += continues(line, next) ? " " : "\n"
            }
        }
        return result
    }

    private static func trimmed(_ line: Substring) -> String {
        line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func hyphenAndSpaces(_ line: Substring) -> Int {
        line.reversed().prefix(while: \.isWhitespace).count + 1
    }

    /// The line's last character that isn't a space, and the one just before it once runs of spaces are
    /// one space, which is what tidying the line would leave.
    private static func ending(_ line: Substring) -> (last: Character, before: Character?)? {
        guard let end = line.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        let before = end > line.startIndex ? line[line.index(before: end)] : nil
        return (line[end], before.map { $0.isWhitespace ? " " : $0 })
    }

    /// Whether the line, tidied, is at least `count` characters long.
    private static func isLong(_ line: Substring, _ count: Int) -> Bool {
        var length = 0
        var inSpace = false
        for character in line.drop(while: \.isWhitespace) {
            if character.isWhitespace {
                inSpace = true
                continue
            }
            length += inSpace ? 2 : 1
            inSpace = false
            if length >= count { return true }
        }
        return false
    }

    private static func splitsWord(_ line: Substring, _ next: Substring) -> Bool {
        guard let end = ending(line), end.last == "-", end.before?.isLetter == true else { return false }
        return next.first { !$0.isWhitespace }?.isLowercase == true
    }

    private static func continues(_ line: Substring, _ next: Substring) -> Bool {
        guard let last = ending(line)?.last, let first = next.first(where: { !$0.isWhitespace }) else { return false }
        if ".!?:".contains(last), !carriesOn(line) { return false }
        if first == "•" || first == "-" || first == "*" || startsList(next) { return false }
        return first.isLowercase || isLong(line, wrappedLine)
    }

    private static func startsList(_ line: Substring) -> Bool {
        guard let word = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).first, let last = word.last,
              ".)".contains(last) else { return false }
        return word.dropLast().allSatisfy(\.isNumber)
    }

    /// True when text ends mid-sentence: on an abbreviation, an initial, or a list number.
    private static func carriesOn(_ text: Substring) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard let word = words.last, word.hasSuffix(".") else { return false }
        // A short line in capitals, like "CHAPTER I.", is a heading, and its "I." is a numeral.
        if words.count > 1, words.count <= 6, text.contains(where: \.isLetter), !text.contains(where: \.isLowercase) { return false }
        let bare = word.dropLast().drop { !$0.isLetter && !$0.isNumber }
        if bare.count == 1, bare.first?.isUppercase == true { return true }
        if words.count == 1, !bare.isEmpty, bare.allSatisfy(\.isNumber) { return true }
        return abbreviations.contains(bare.lowercased())
    }

    private static func pieces(of text: String, in range: Range<String.Index>) -> [Sentence] {
        var pieces: [Sentence] = []
        var start = range.lowerBound
        while start < range.upperBound {
            var end = text.index(start, offsetBy: maxSentenceLength, limitedBy: range.upperBound) ?? range.upperBound
            if end < range.upperBound, let space = text[start..<end].lastIndex(where: \.isWhitespace), space > start {
                end = space
            }
            let piece = trimmed(Substring(text[start..<end].filter { $0 != joined }))
            // Bullets, rules, page numbers, and table figures have nothing to read.
            if piece.contains(where: \.isLetter) {
                pieces.append(Sentence(text: piece, offset: start.utf16Offset(in: text), raw: String(text[start..<end])))
            }
            start = end
        }
        return pieces
    }

    /// The sentence holding `offset`. An offset past the end, from a note since cut short, lands on
    /// the last sentence.
    public func index(at offset: Int) -> Int {
        sentences.lastIndex { $0.offset <= offset } ?? 0
    }

    /// Where a sentence sits in the document, without the spaces around it.
    public func range(ofSentence index: Int) -> Range<Int>? {
        guard sentences.indices.contains(index) else { return nil }
        let sentence = sentences[index]
        guard let first = sentence.rawOffsets.first, let last = sentence.rawOffsets.last else { return nil }
        return (sentence.offset + first)..<(sentence.offset + min(last + 1, sentence.rawLength))
    }

    /// Where the word `spoken` has reached sits in the document.
    public func range(ofWordIn index: Int, spoken: Int) -> Range<Int>? {
        guard sentences.indices.contains(index) else { return nil }
        let sentence = sentences[index]
        let units = Array(sentence.text.utf16)
        guard !units.isEmpty else { return nil }
        var start = min(max(spoken, 0), units.count - 1)
        // A pause can land between words, so the highlight stays on the word before it.
        while start > 0, units[start] == Sentence.space { start -= 1 }
        var end = start
        while start > 0, units[start - 1] != Sentence.space { start -= 1 }
        while end + 1 < units.count, units[end + 1] != Sentence.space { end += 1 }
        let offsets = sentence.rawOffsets
        return (sentence.offset + offsets[start])..<(sentence.offset + min(offsets[end] + 1, sentence.rawLength))
    }

    /// `spoken` is how far into the sentence speech has reached, so the bar moves between sentences too.
    public func progress(at index: Int, spoken: Int = 0) -> Double {
        guard length > 0, sentences.indices.contains(index) else { return 0 }
        let sentence = sentences[index]
        return Double(sentence.offset + min(max(spoken, 0), sentence.text.utf16.count)) / Double(length)
    }
}
