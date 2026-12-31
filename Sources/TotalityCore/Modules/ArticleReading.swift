import Foundation

/// The article text of a publisher's public page, read once for the person to keep (NEWS-04).
public protocol ArticleReading: Sendable {
    /// Plain text, or nil where there's none to keep: a paywall, noarchive, no article or no answer.
    func articleText(at url: URL) async -> String?
}
