import Foundation

/// Destinations available to a tapped link in a document, an email, or a message.
public enum ContentLink: Equatable, Sendable {
    case web
    case system

    public static func destination(for url: URL) -> Self? {
        switch url.scheme?.lowercased() {
        case "http", "https":
            guard url.host()?.isEmpty == false, url.user() == nil, url.password() == nil else { return nil }
            return .web
        case "mailto", "tel", "maps":
            return .system
        default:
            return nil
        }
    }
}
