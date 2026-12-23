import Foundation

/// Which part of a copy a post is. A shared list, doc or database that doesn't fit in one post goes to
/// someone who joined later as several; a copy that fits in one carries none.
public struct CopyPart: Codable, Equatable, Sendable {
    public let id: UUID
    /// From 1 to `of`.
    public let part: Int
    public let of: Int

    public init(id: UUID, part: Int, of: Int) {
        self.id = id
        self.part = part
        self.of = of
    }

    public var isLast: Bool { part >= of }
    var isValid: Bool { (2...1000).contains(of) && (1...of).contains(part) }
}

/// Puts copies back together as a room's history is replayed, so half a copy is never taken for a whole one.
public struct CopyTracker: Equatable, Sendable {
    public enum Progress: Equatable, Sendable {
        /// More is to come, or a part was lost.
        case partial
        /// Every part came, and nothing unreadable came between them.
        case whole
        /// Every part came, but something else sent meanwhile couldn't be opened.
        case wholeWithGap
    }

    private struct Seen: Equatable, Sendable {
        let of: Int
        var parts: Set<Int> = []
        var isClean = true
    }

    private var copies: [UUID: Seen] = [:]

    public init() {}

    public mutating func sawUnreadable() {
        for id in copies.keys { copies[id]?.isClean = false }
    }

    /// Whether a part belongs to its copy and hasn't come before. Ask before keeping what it holds.
    public func accepts(_ part: CopyPart) -> Bool {
        guard part.isValid else { return false }
        guard let seen = copies[part.id] else { return true }
        return seen.of == part.of && !seen.parts.contains(part.part)
    }

    /// Takes a post of a copy. One without a part is a whole copy by itself.
    public mutating func take(_ part: CopyPart?) -> Progress {
        guard let part else { return .whole }
        guard part.isValid else { return .partial }
        var seen = copies[part.id] ?? Seen(of: part.of)
        // The first part says how many there are. One that disagrees belongs to no copy.
        guard seen.of == part.of else { return .partial }
        seen.parts.insert(part.part)
        guard seen.parts.count == part.of else {
            copies[part.id] = seen
            return .partial
        }
        copies[part.id] = nil
        return seen.isClean ? .whole : .wholeWithGap
    }
}
