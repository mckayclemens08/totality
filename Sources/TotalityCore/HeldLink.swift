import Foundation

/// A link opened before there's anywhere to show it (signed out, or the account's space still opening).
/// It's kept in memory only, since a group's invitation carries its secret, and handed over once.
public struct HeldLink: Equatable, Sendable {
    public private(set) var url: URL?

    public init() {}

    /// The link to open now, or nil while it waits. A newer link takes an older one's place.
    public mutating func open(_ url: URL, ready: Bool) -> URL? {
        self.url = url
        return take(ready: ready)
    }

    public mutating func take(ready: Bool) -> URL? {
        guard ready, let url else { return nil }
        self.url = nil
        return url
    }
}
