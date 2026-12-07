import Foundation
import Observation

/// Where http/https links from content screens open by default.
public enum LinkOpenPreference: String, CaseIterable, Codable, Hashable, Sendable {
    case totality
    case safari

    public var title: String {
        switch self {
        case .totality: "Totality"
        case .safari: "Safari"
        }
    }
}

/// Device preference for opening outside links from Totality screens.
@MainActor
@Observable
public final class LinkPreferences {
    public static let shared = LinkPreferences()
    public static let storageKey = "app.openLinksIn"

    private let defaults: UserDefaults

    public var destination: LinkOpenPreference {
        didSet { defaults.set(destination.rawValue, forKey: Self.storageKey) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.storageKey),
           let stored = LinkOpenPreference(rawValue: raw) {
            destination = stored
        } else {
            destination = .totality
        }
    }
}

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

    /// Resolves the destination after applying the person's `Open links in` preference.
    /// `mailto`, `tel`, and `maps` always go to the system; invalid links stay rejected.
    public static func resolvedDestination(for url: URL, preference: LinkOpenPreference) -> Self? {
        switch destination(for: url) {
        case .web:
            return preference == .safari ? .system : .web
        case .system:
            return .system
        case nil:
            return nil
        }
    }
}
