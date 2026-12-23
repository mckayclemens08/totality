import Foundation

/// A private group reply, sent as an ordinary encrypted message to one person or a few: words anyone can read,
/// then a last line Totality reads. Screens and alerts show only the words.
public enum PrivatePost {
    private static let marker = "\nTotality/1 "

    public static func body(_ words: String, group: String, post: String) -> String {
        words + marker + group + " " + post
    }

    /// The message without Totality's own line. Anything that isn't exactly that line stays as written.
    public static func words(_ body: String) -> String {
        guard let found = split(body) else { return body }
        return String(body[..<found.start])
    }

    /// What the last line carries, when it's about this group.
    public static func post(in body: String, group: String) -> String? {
        guard let found = split(body), found.group == group else { return nil }
        return String(found.post)
    }

    public static func isOne(_ body: String) -> Bool { split(body) != nil }

    private static func split(_ body: String) -> (start: String.Index, group: Substring, post: Substring)? {
        guard let range = body.range(of: marker, options: .backwards) else { return nil }
        let line = body[range.upperBound...]
        guard !line.contains("\n"), line.hasPrefix("!"), line.hasSuffix("}"),
              let space = line.firstIndex(of: " ") else { return nil }
        let post = line[line.index(after: space)...]
        guard post.hasPrefix("{") else { return nil }
        return (range.lowerBound, line[..<space], post)
    }
}
