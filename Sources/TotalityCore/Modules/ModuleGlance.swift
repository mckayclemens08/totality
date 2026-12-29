import Foundation

/// Saved visual metadata so the Reader hero renders the exact same illustrated layout before live data finishes loading (HOME-17).
public struct GlanceHero: Codable, Sendable, Equatable {
    public let itemID: UUID
    public let title: String
    public let detail: String?
    public let progress: Double?

    public init(itemID: UUID, title: String, detail: String? = nil, progress: Double? = nil) {
        self.itemID = itemID
        self.title = title
        self.detail = detail
        self.progress = progress
    }
}

/// What a module shows on its home tile: short lines, most important first. A bigger tile shows more
/// of them. These come from private content, so they stay in memory on this device.
public struct ModuleGlance: Equatable, Sendable {
    public let lines: [String]
    /// There's nothing to show yet, so the tile says so without raising its voice.
    public let isQuiet: Bool
    /// Restored from an encrypted saved copy while the module is still loading (HOME-17).
    /// Distinct from quiet/empty states so returning users see saved content instead of first-use prompts.
    public let isSaved: Bool
    /// Exact item reference so tapping a saved hero/tile opens that item once ready (HOME-06/18).
    public let reference: ContentRef?
    /// Exact per-row destination so tapping a saved line routes through late-arrival handling (HOME-06/18).
    public let lineTargets: [NotificationTarget?]
    /// Saved hero presentation so Home never flashes from plain text to colored card while opening (Closing 13).
    public let hero: GlanceHero?

    public init(
        lines: [String],
        isQuiet: Bool = false,
        isSaved: Bool = false,
        reference: ContentRef? = nil,
        lineTargets: [NotificationTarget?] = [],
        hero: GlanceHero? = nil
    ) {
        self.lines = lines
        self.isQuiet = isQuiet
        self.isSaved = isSaved
        self.reference = reference
        self.lineTargets = lineTargets
        self.hero = hero
    }
}
