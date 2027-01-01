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
        // Keys first, so a label in front ("Recovery key: K7QF-…") can't break the run of groups apart.
        result = replace(groupedKey, in: result) { match, ns in
            let found = ns.substring(with: match.range)
            return looksLikeKey(found) ? mask : found
        }
        result = replace(labelledPhrase, in: result) { match, ns in
            // Keep the label ("Password: ") and hide the rest of the line, which may be several words.
            ns.substring(with: match.range(at: 1)) + mask
        }
        result = replace(spokenPassword, in: result) { match, ns in
            ns.substring(with: match.range(at: 1)) + mask
        }
        result = replace(labelledWord, in: result) { match, ns in
            ns.substring(with: match.range(at: 1)) + mask
        }
        result = replace(longToken, in: result) { match, ns in
            let found = ns.substring(with: match.range)
            let hasDigit = found.contains(where: \.isNumber)
            let hasLetter = found.contains(where: \.isLetter)
            return hasDigit && hasLetter ? mask : found
        }
        return hideCodesNearCodeWords(result)
    }

    /// Whether the text carries something this redactor hides.
    public static func containsSecret(_ text: String) -> Bool { redact(text) != text }

    // "password: correct horse battery staple", "API key = sk-…": the rest of the line.
    private static let labelledPhrase = try! NSRegularExpression(
        pattern: #"(?i)\b((?:password|passphrase|pwd|pw|api key|secret key|secret|recovery key|private key)\s*(?:is\s*)?[:=\-]\s*)[^\n]+"#)
    // "My password is hunter2", "the passcode for the gate is 4821": the word after. Words that say something
    // about a password ("is wrong", "is on the fridge") stay.
    private static let spokenPassword = try! NSRegularExpression(
        pattern: #"(?i)\b((?:password|passphrase|passcode|pwd|pin)(?:\s+(?:for|to|on|of)\s+[^\n.:]{1,30}?)?\s+(?:is|was)\s+)(?!(?:not|no|wrong|incorrect|on|in|at|the|a|an|too|required|expired|still|my|your|our|their|for|to|reset|changed|saved|stored|missing|correct|right|the same|weak|strong|being|now|also|very|fine|hidden|one|that)\b|\[)[^\s,;]+"#)
    // "PIN: 4821", "passcode - 1234": one word.
    private static let labelledWord = try! NSRegularExpression(
        pattern: #"(?i)\b((?:pin|passcode|code)\s*[:=]\s*)[^\s,;]+"#)
    // Four or more space- or dash-separated groups of four letters or digits, like a recovery key.
    private static let groupedKey = try! NSRegularExpression(
        pattern: #"\b(?:[A-Za-z0-9]{4}[ \-]){3,}[A-Za-z0-9]{4}\b"#)
    // One unbroken run of 32 or more key characters, including base64's "+", "/" and "=" ends.
    private static let longToken = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_\-+=/])[A-Za-z0-9_\-+/]{32,}={0,2}(?![A-Za-z0-9_\-+=/])"#)
    // A standalone run of four to eight digits, not part of a phone number, price, time or longer number.
    private static let shortCode = try! NSRegularExpression(
        pattern: #"(?<![\d$£€#(])(?<!\d[.,:/\-])\b\d{4,8}\b(?!\d|[.,:/\-]\d|\))"#)
    private static let codeWords = try! NSRegularExpression(
        pattern: #"(?i)\b(code|passcode|verification|verify|one[- ]time|otp|2fa|two[- ]factor|sign[- ]?in|log[- ]?in|pin)\b"#)
    private static let notSecretCodes = ["zip", "postal", "area", "country", "promo", "discount", "coupon", "door", "dress", "source", "qr"]

    /// Hides four-to-eight-digit codes only near a word like "code" or "sign-in": up to 40 characters
    /// after it ("Your login code is 482913") or 20 before ("482913 is your code"). Elsewhere, numbers like
    /// ZIP codes, street numbers and phone numbers stay. "ZIP code", "area code" and the like don't count.
    private static func hideCodesNearCodeWords(_ text: String) -> String {
        let ns = text as NSString
        var windows: [(range: NSRange, strong: Bool)] = []
        for match in codeWords.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let before = ns.substring(to: match.range.location).lowercased()
            let previous = before.split(whereSeparator: { !$0.isLetter }).last.map(String.init) ?? ""
            if notSecretCodes.contains(previous) { continue }
            let start = max(0, match.range.location - 20)
            let end = min(ns.length, match.range.location + match.range.length + 40)
            // "code", "OTP" and the like name a code outright; "sign in" may sit next to a year ("2026 recap").
            let word = ns.substring(with: match.range).lowercased()
            let strong = ["code", "passcode", "otp", "2fa", "verification", "verify", "pin"].contains(word)
                || word.hasPrefix("one") || word.hasPrefix("two")
            windows.append((NSRange(location: start, length: end - start), strong))
        }
        guard !windows.isEmpty else { return text }
        return replace(shortCode, in: text) { match, ns in
            let found = ns.substring(with: match.range)
            let covering = windows.filter { NSIntersectionRange($0.range, match.range).length == match.range.length }
            guard !covering.isEmpty else { return found }
            let isYear = found.count == 4 && (Int(found).map { (1900...2099).contains($0) } ?? false)
            return isYear && !covering.contains(where: \.strong) ? found : mask
        }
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

    private static let narrationStart = try! NSRegularExpression(pattern:
        #"(?i)^\s*[-•]?\s*(the user |sure,? here|the summary would|a summary would)"#)

    /// Whether a line starting like this may still be cut once it's finished.
    static func mayNarrate(_ line: String) -> Bool {
        narrationStart.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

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
