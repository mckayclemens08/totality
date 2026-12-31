import Foundation

/// An answer's words as they're written. Only what nothing later can change is let through: no stop mark,
/// nothing the secret redaction would hide and no narration the cleaner would drop is shown and taken back.
enum AskStream {
    /// Takes safe text, always the whole answer so far.
    @TaskLocal static var listener: (@Sendable (String) -> Void)?
    /// Takes the model's own text so far. Set only around the answer a person reads.
    @TaskLocal static var raw: (@Sendable (String) -> Void)?

    /// Kept back behind the last shown sentence: a code word this far on can still hide a number before it.
    static let lookahead = 48

    /// The whole sentences and lines at the start of `text` that stay as they are however it goes on.
    static func safe(_ text: String) -> String {
        var text = Substring(text).drop(while: \.isWhitespace)
        for mark in ["<|", "</"] {
            if let range = text.range(of: mark) { text = text[..<range.lowerBound] }
        }
        let shown = Array(AISecretRedactor.redact(String(text)))
        var end = 0
        var lineStart = 0
        for index in shown.indices where shown.count - index >= lookahead {
            if index == lineStart, AIAnswerCleaner.mayNarrate(String(shown[index...].prefix(40))) { break }
            if shown[index] == "\n" {
                end = index
                lineStart = index + 1
            } else if shown[index] == " ", index > 0, ".!?".contains(shown[index - 1]) {
                end = index
            }
        }
        return String(shown[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
