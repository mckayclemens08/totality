import CryptoKit
import Foundation

/// A content-addressed passage anchor so reading checkpoints survive rotation, font scaling, and small edits.
public struct ReadingAnchor: Codable, Equatable, Sendable {
    public struct ResolvedPlace: Equatable, Sendable {
        public enum Strategy: Equatable, Sendable {
            case exactRevision
            case snippetAnchor
            case fallback
        }

        public let offset: Int
        public let fraction: Double
        public let strategy: Strategy

        public init(offset: Int, fraction: Double, strategy: Strategy) {
            self.offset = offset
            self.fraction = fraction
            self.strategy = strategy
        }
    }

    private static let maxSnippetUTF16 = 96
    private static let minHalfSnippetChars = 16

    public var contentHash: String
    public var snippet: String
    public var offset: Int?
    public var fraction: Double?
    /// Distance in UTF-16 units from the start of `snippet` to the anchored offset.
    public var snippetLead: Int?

    public init(
        contentHash: String,
        snippet: String,
        offset: Int? = nil,
        fraction: Double? = nil,
        snippetLead: Int? = nil
    ) {
        self.contentHash = contentHash
        self.snippet = snippet
        self.offset = offset
        self.fraction = fraction
        self.snippetLead = snippetLead
    }

    public static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func capture(in text: String, offset: Int?, fraction: Double? = nil) -> ReadingAnchor? {
        let total = text.utf16.count
        guard total > 0 else { return nil }
        let rawOffset = offset ?? fraction.map { Int((min(max($0, 0), 1) * Double(total)).rounded()) } ?? 0
        let clampedOffset = min(max(rawOffset, 0), total)
        let resolvedFraction = fraction.map { min(max($0, 0), 1) } ?? (Double(clampedOffset) / Double(total))

        let desiredStart = min(max(0, clampedOffset - 16), max(0, total - 64))
        let desiredEnd = min(total, desiredStart + maxSnippetUTF16)
        var startIdx = stringIndex(utf16Offset: desiredStart, in: text)
        let endIdx = stringIndex(utf16Offset: desiredEnd, in: text)
        let targetIdx = stringIndex(utf16Offset: clampedOffset, in: text)

        // Snap start back slightly to a word boundary if one sits nearby before the target.
        if startIdx > text.startIndex, let space = text[text.startIndex..<startIdx].lastIndex(where: \.isWhitespace) {
            let candidate = text.index(after: space)
            if candidate <= targetIdx, text.utf16.distance(from: candidate, to: startIdx) <= 16 {
                startIdx = candidate
            }
        }

        let slice = text[startIdx..<endIdx]
        let trimmedStart = slice.firstIndex(where: { !$0.isWhitespace }) ?? slice.endIndex
        let trimmedEnd = slice.lastIndex(where: { !$0.isWhitespace }).map { slice.index(after: $0) } ?? trimmedStart
        let snippet = trimmedStart < trimmedEnd ? String(slice[trimmedStart..<trimmedEnd]) : ""
        let lead = snippet.isEmpty
            ? 0
            : min(max(text.utf16.distance(from: trimmedStart, to: targetIdx), 0), snippet.utf16.count)

        return ReadingAnchor(
            contentHash: hash(text),
            snippet: snippet,
            offset: clampedOffset,
            fraction: resolvedFraction,
            snippetLead: lead
        )
    }

    public func resolve(
        in currentText: String,
        fallbackOffset: Int? = nil,
        fallbackFraction: Double? = nil
    ) -> ResolvedPlace {
        let total = currentText.utf16.count
        guard total > 0 else { return ResolvedPlace(offset: 0, fraction: 0, strategy: .fallback) }

        let expectedFraction = min(max(fallbackFraction ?? fraction ?? 0, 0), 1)
        let expectedOffset = min(
            max(offset ?? fallbackOffset ?? Int((expectedFraction * Double(total)).rounded()), 0),
            total
        )

        if contentHash == Self.hash(currentText) {
            let frac = Double(resolvedOffset: expectedOffset, total: total)
            return ResolvedPlace(offset: expectedOffset, fraction: frac, strategy: .exactRevision)
        }

        if !snippet.isEmpty {
            if let match = nearestMatch(of: snippet, in: currentText, near: expectedOffset) {
                let lead = min(max(snippetLead ?? 0, 0), snippet.utf16.count)
                let resolved = min(match + lead, total)
                return ResolvedPlace(
                    offset: resolved,
                    fraction: Double(resolvedOffset: resolved, total: total),
                    strategy: .snippetAnchor
                )
            }
            if snippet.count >= Self.minHalfSnippetChars * 2 {
                let mid = snippet.index(snippet.startIndex, offsetBy: snippet.count / 2)
                let firstHalf = String(snippet[..<mid])
                let secondHalf = String(snippet[mid...])
                if firstHalf.count >= Self.minHalfSnippetChars,
                   let match = nearestMatch(of: firstHalf, in: currentText, near: expectedOffset) {
                    let lead = min(max(snippetLead ?? 0, 0), firstHalf.utf16.count)
                    let resolved = min(match + lead, total)
                    return ResolvedPlace(
                        offset: resolved,
                        fraction: Double(resolvedOffset: resolved, total: total),
                        strategy: .snippetAnchor
                    )
                }
                if secondHalf.count >= Self.minHalfSnippetChars,
                   let match = nearestMatch(of: secondHalf, in: currentText, near: expectedOffset) {
                    let firstLength = snippet.utf16.count - secondHalf.utf16.count
                    let lead = min(max((snippetLead ?? 0) - firstLength, 0), secondHalf.utf16.count)
                    let resolved = min(match + lead, total)
                    return ResolvedPlace(
                        offset: resolved,
                        fraction: Double(resolvedOffset: resolved, total: total),
                        strategy: .snippetAnchor
                    )
                }
            }
            if let normalizedOffset = normalizedMatch(of: snippet, in: currentText, near: expectedOffset, lead: snippetLead ?? 0) {
                let resolved = min(max(normalizedOffset, 0), total)
                return ResolvedPlace(
                    offset: resolved,
                    fraction: Double(resolvedOffset: resolved, total: total),
                    strategy: .snippetAnchor
                )
            }
        }

        if let fallbackOffset, fallbackOffset > 0 {
            let clamped = min(fallbackOffset, total)
            let frac = fallbackFraction.map { min(max($0, 0), 1) } ?? Double(resolvedOffset: clamped, total: total)
            return ResolvedPlace(offset: clamped, fraction: frac, strategy: .fallback)
        }
        if let explicitFraction = fallbackFraction ?? fraction {
            let clampedFrac = min(max(explicitFraction, 0), 1)
            let clampedOffset = min(max(Int((clampedFrac * Double(total)).rounded()), 0), total)
            return ResolvedPlace(offset: clampedOffset, fraction: clampedFrac, strategy: .fallback)
        }
        if let savedOffset = offset {
            let clamped = min(max(savedOffset, 0), total)
            return ResolvedPlace(
                offset: clamped,
                fraction: Double(resolvedOffset: clamped, total: total),
                strategy: .fallback
            )
        }
        return ResolvedPlace(offset: 0, fraction: 0, strategy: .fallback)
    }

    private func nearestMatch(of needle: String, in haystack: String, near expected: Int) -> Int? {
        var best: Int?
        var bestDistance = Int.max
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, options: [], range: searchStart..<haystack.endIndex) {
            let utf16Start = range.lowerBound.utf16Offset(in: haystack)
            let distance = abs(utf16Start - expected)
            if distance < bestDistance {
                bestDistance = distance
                best = utf16Start
            }
            searchStart = haystack.index(after: range.lowerBound)
        }
        return best
    }

    private func normalizedMatch(of needle: String, in haystack: String, near expected: Int, lead: Int) -> Int? {
        let collapsedNeedle = Self.collapseWhitespace(needle)
        guard !collapsedNeedle.isEmpty else { return nil }
        var normalized = ""
        var utf16Offsets: [Int] = []
        normalized.reserveCapacity(haystack.count)
        utf16Offsets.reserveCapacity(haystack.count)
        var inSpace = true
        var currentUTF16 = 0
        for character in haystack {
            let charUTF16 = String(character).utf16.count
            if character.isWhitespace {
                if !inSpace {
                    normalized.append(" ")
                    utf16Offsets.append(currentUTF16)
                    inSpace = true
                }
            } else {
                normalized.append(character)
                utf16Offsets.append(currentUTF16)
                inSpace = false
            }
            currentUTF16 += charUTF16
        }
        guard let bestNormalized = nearestMatch(of: collapsedNeedle, in: normalized, near: expected) else { return nil }
        let charIndex = normalized.utf16.index(normalized.utf16.startIndex, offsetBy: bestNormalized)
        let scalarPosition = normalized.distance(from: normalized.startIndex, to: charIndex)
        guard utf16Offsets.indices.contains(scalarPosition) else { return nil }
        return utf16Offsets[scalarPosition] + min(max(lead, 0), collapsedNeedle.utf16.count)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func stringIndex(utf16Offset: Int, in text: String) -> String.Index {
        let clamped = min(max(utf16Offset, 0), text.utf16.count)
        var utf16Idx = text.utf16.index(text.utf16.startIndex, offsetBy: clamped)
        while utf16Idx > text.utf16.startIndex, utf16Idx.samePosition(in: text) == nil {
            utf16Idx = text.utf16.index(before: utf16Idx)
        }
        return utf16Idx.samePosition(in: text) ?? text.startIndex
    }
}

private extension Double {
    init(resolvedOffset: Int, total: Int) {
        self = total > 0 ? min(max(Double(resolvedOffset) / Double(total), 0), 1) : 0
    }
}

/// Where the person stopped in a Reader file, so it opens there on any of their devices.
public struct ReadingPlace: Codable, Equatable, Sendable {
    public enum Spot: Codable, Equatable, Sendable {
        /// A PDF's page, counted from zero.
        case pdf(page: Int)
        /// An EPUB or HTML file: the chapter's path and how far through it, from 0 to 1.
        case book(chapter: String, progress: Double)
        /// A doc: how far down, from 0 to 1, and where the cursor was in its text.
        case doc(scroll: Double, cursor: Int)
    }

    public var spot: Spot
    /// Where Listen was in the item's text, when it had been playing.
    public var listen: Int?
    public var at: Date
    /// Spine order is explicit. EPUB paths need not sort in reading order.
    var spineIndex: Int?
    public var anchor: ReadingAnchor?

    public init(spot: Spot, listen: Int? = nil, at: Date, anchor: ReadingAnchor? = nil) {
        self.spot = spot
        self.listen = listen
        self.at = at
        self.anchor = anchor
    }

    func ahead(of other: ReadingPlace) -> Bool? {
        switch (spot, other.spot) {
        case let (.pdf(a), .pdf(b)): return a > b
        case let (.book(a, x), .book(b, y)):
            if a == b { return x > y }
            if let i = spineIndex, let j = other.spineIndex, i != j { return i > j }
            if let lhs = listen, let rhs = other.listen { return lhs > rhs }
            return nil
        case (.book, .doc), (.doc, .book):
            guard let lhs = listen, let rhs = other.listen else { return nil }
            return lhs > rhs
        default: return nil
        }
    }

    public func resolve(in text: String) -> ReadingAnchor.ResolvedPlace {
        let (fallbackOffset, fallbackFraction): (Int?, Double?) = switch spot {
        case .doc(let scroll, let cursor): (cursor > 0 ? cursor : nil, scroll)
        case .book(_, let progress): (nil, progress)
        case .pdf: (nil, nil)
        }
        if let anchor {
            return anchor.resolve(in: text, fallbackOffset: fallbackOffset, fallbackFraction: fallbackFraction)
        }
        let total = text.utf16.count
        guard total > 0 else { return .init(offset: 0, fraction: 0, strategy: .fallback) }
        if let fallbackOffset {
            let clamped = min(fallbackOffset, total)
            let frac = fallbackFraction.map { min(max($0, 0), 1) } ?? (Double(clamped) / Double(total))
            return .init(offset: clamped, fraction: frac, strategy: .fallback)
        }
        let clampedFrac = min(max(fallbackFraction ?? 0, 0), 1)
        let clampedOffset = min(max(Int((clampedFrac * Double(total)).rounded()), 0), total)
        return .init(offset: clampedOffset, fraction: clampedFrac, strategy: .fallback)
    }

    /// Attaches a content-addressed passage anchor to a legacy checkpoint when text is available.
    public func migrated(for text: String) -> ReadingPlace {
        guard anchor == nil, !text.isEmpty else { return self }
        let resolved = resolve(in: text)
        let captured = ReadingAnchor.capture(in: text, offset: resolved.offset, fraction: resolved.fraction)
        var copy = self
        copy.anchor = captured
        return copy
    }
}

/// Every reading place of one person, as one record. It's sealed and synced as a single object, so the
/// server learns only that the record changed, never which item was opened or when.
public struct ReadingPlaces: Codable, Equatable, Sendable {
    public var places: [UUID: ReadingPlace] = [:]
    /// When an item's place was dropped because the item was deleted, so an older copy can't bring it back.
    public var removed: [UUID: Date] = [:]

    /// The most removals remembered. Older ones are long since everywhere.
    static let mostRemoved = 500

    public init(places: [UUID: ReadingPlace] = [:], removed: [UUID: Date] = [:]) {
        self.places = places
        self.removed = removed
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        places = try values.decodeIfPresent([UUID: ReadingPlace].self, forKey: .places) ?? [:]
        removed = try values.decodeIfPresent([UUID: Date].self, forKey: .removed) ?? [:]
    }

    /// Apply deletions before comparing progress so a removed far page cannot
    /// hide a new reading of the same file.
    public static func merged(_ one: ReadingPlaces, _ other: ReadingPlaces) -> ReadingPlaces {
        let removed = one.removed.merging(other.removed, uniquingKeysWith: max)
        func kept(_ value: ReadingPlaces) -> [UUID: ReadingPlace] {
            value.places.filter { id, place in removed[id].map { $0 < place.at } ?? true }
        }
        return ReadingPlaces(places: kept(one).merging(kept(other), uniquingKeysWith: newer), removed: removed).normalized()
    }

    /// Prefer the farther page for comparable books and PDFs, then the later place. Two set at the same moment are told apart by what they hold, so a merge
    /// gives the same answer whichever way round it's done.
    private static func newer(_ one: ReadingPlace, _ other: ReadingPlace) -> ReadingPlace {
        if one.ahead(of: other) == true { return one }
        if other.ahead(of: one) == true { return other }
        if one.at != other.at { return one.at > other.at ? one : other }
        return String(describing: one) >= String(describing: other) ? one : other
    }

    func normalized() -> ReadingPlaces {
        let kept = places.filter { id, place in removed[id].map { $0 < place.at } ?? true }
        let latest = removed.sorted { ($0.value, $0.key.uuidString) > ($1.value, $1.key.uuidString) }.prefix(Self.mostRemoved)
        return ReadingPlaces(places: kept, removed: Dictionary(uniqueKeysWithValues: latest.map { ($0.key, $0.value) }))
    }

    /// Records a place, unless a newer one is already here.
    mutating func set(_ place: ReadingPlace, for id: UUID) {
        if let kept = places[id], kept.at > place.at || kept.ahead(of: place) == true { return }
        places[id] = place
        removed[id] = nil
    }

    /// Upgrades a legacy checkpoint in-place with a revision-aware passage anchor when text is known.
    @discardableResult
    public mutating func migrate(_ id: UUID, text: String) -> ReadingPlace? {
        guard let existing = places[id] else { return nil }
        let upgraded = existing.migrated(for: text)
        places[id] = upgraded
        return upgraded
    }

    /// Drops the places of items that no longer exist, remembering when, so other devices drop them too.
    mutating func prune(keeping ids: Set<UUID>, at date: Date) {
        for id in places.keys where !ids.contains(id) {
            places[id] = nil
            removed[id] = date
        }
        self = normalized()
    }

    /// Where to open an item. When Read along is on and Listen got further than the reading did, Listen's
    /// place wins, so the page opens on what was last heard.
    public func opening(_ id: UUID, listenOffset: Int?, readAlong: Bool, readingOffset: Int?) -> Opening? {
        let place = places[id]
        if readAlong, let listenOffset, listenOffset > (readingOffset ?? place?.listen ?? -1) {
            return .listen(listenOffset)
        }
        return place.map { .spot($0.spot) }
    }

    public enum Opening: Equatable, Sendable {
        case spot(ReadingPlace.Spot)
        /// Open where this place in Listen's text is.
        case listen(Int)
    }
}
