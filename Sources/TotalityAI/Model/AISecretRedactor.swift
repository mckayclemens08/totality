import Foundation

/// Hides secrets before Ask Totality's model sees text, and again before an answer, a chat
/// message or an activity entry is shown or saved: recovery keys, one-time sign-in codes,
/// written-down passwords and long tokens. Seen in the 2026-12-13 walkthrough, where a note's
/// recovery key was repeated in chat and a Spotify login code was kept in the activity log.
public enum AISecretRedactor {
    public static let mask = "[hidden]"

    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        result = replace(labelled, in: result) { match, ns in
            // Keep the label ("Password: ") and hide what follows it.
            let label = ns.substring(with: match.range(at: 1))
            return label + mask
        }
        result = replace(groupedKey, in: result) { match, ns in
            let found = ns.substring(with: match.range)
            return looksLikeKey(found) ? mask : found
        }
        result = replace(longToken, in: result) { match, ns in
            let found = ns.substring(with: match.range)
            let hasDigit = found.contains(where: \.isNumber)
            let hasLetter = found.contains(where: \.isLetter)
            return hasDigit && hasLetter ? mask : found
        }
        if mentionsCode(result) {
            result = replace(shortCode, in: result) { match, ns in
                let found = ns.substring(with: match.range)
                // Years read as dates, not codes.
                if found.count == 4, let year = Int(found), (1900...2099).contains(year) { return found }
                return mask
            }
        }
        return result
    }

    /// Whether the text carries something this redactor hides.
    public static func containsSecret(_ text: String) -> Bool { redact(text) != text }

    // "password: hunter2", "PIN = 4821", "passcode - 1234"
    private static let labelled = try! NSRegularExpression(
        pattern: #"(?i)\b((?:password|passcode|passphrase|pin|api key|secret|recovery key)\s*[:=\-]\s*)\S+"#)
    // Four or more space- or dash-separated groups of four letters or digits, like a recovery key.
    private static let groupedKey = try! NSRegularExpression(
        pattern: #"\b(?:[A-Za-z0-9]{4}[ \-]){3,}[A-Za-z0-9]{4}\b"#)
    // One unbroken run of 32 or more key characters.
    private static let longToken = try! NSRegularExpression(pattern: #"\b[A-Za-z0-9_\-+=]{32,}\b"#)
    // A standalone run of four to eight digits.
    private static let shortCode = try! NSRegularExpression(pattern: #"(?<![\d$£€.,:/])\b\d{4,8}\b(?![\d.,:/])"#)
    private static let codeWords = try! NSRegularExpression(
        pattern: #"(?i)\b(code|passcode|verification|verify|one[- ]time|otp|2fa|two[- ]factor|sign[- ]?in|log[- ]?in|security code|pin)\b"#)

    private static func mentionsCode(_ text: String) -> Bool {
        codeWords.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// A run of four-character groups is a key when it mixes digits with letters, as generated
    /// keys do, rather than being a run of short words.
    private static func looksLikeKey(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber).count
        let uppers = text.filter(\.isUppercase).count
        let lowers = text.filter(\.isLowercase).count
        return digits >= 2 && (uppers + lowers) >= 4 && (uppers > 0 || digits >= 4)
    }

    private static func replace(_ regex: NSRegularExpression, in text: String,
                                with make: (NSTextCheckingResult, NSString) -> String) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = ""
        var cursor = 0
        for match in matches {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            out += make(match, ns)
            cursor = match.range.location + match.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }
}

/// Cleans the small on-device model's habit of narrating the request ("The user is asking for a
/// summary…") instead of answering the person.
public enum AIAnswerCleaner {
    public static func clean(_ answer: String) -> String {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = trimmed.components(separatedBy: "\n")
        lines = lines.compactMap { line in
            let stripped = stripNarration(line)
            return stripped
        }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? trimmed : joined
    }

    private static let narration = try! NSRegularExpression(pattern:
        #"(?i)^\s*[-•]?\s*(the user (is asking|has asked|has requested|has provided|wants|requested|asked)[^.:\n]*[.:]\s*|sure,? here(’|')s (a|the) summary[^:\n]*:\s*|the summary would (typically )?be[^.:\n]*[.:]\s*|a summary would be:?\s*)"#)

    private static func stripNarration(_ line: String) -> String? {
        var current = line
        // Strip repeated narration openers at the start of the line.
        for _ in 0..<3 {
            let ns = current as NSString
            guard let match = narration.firstMatch(in: current, range: NSRange(location: 0, length: ns.length)) else { break }
            current = ns.substring(from: match.range.location + match.range.length)
        }
        if current.trimmingCharacters(in: .whitespaces).isEmpty, !line.trimmingCharacters(in: .whitespaces).isEmpty {
            return nil
        }
        return current
    }
}
