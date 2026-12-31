import Foundation

/// A trail's "Fastest up" (step 6 mockup, Ranked hiking): along the trail from its lowest point to its highest.
/// Only trails with a real climb have one.
public struct TimedClimb: Codable, Hashable, Sendable {
    public var start: GeoPoint
    public var top: GeoPoint
    /// Along the trail, start to top.
    public var metres: Double
    public var gain: Double

    /// A climb this small isn't timed.
    public static let leastGain = 100.0
    /// How near a fix must come to the start or the top to count as being there.
    public static let reach = 30.0

    /// The trail's timed climb, from its elevation profile, which matches `GeoLine.sampled(points, count:)`.
    public static func of(_ trail: Trail) -> TimedClimb? {
        guard !trail.isImported, let profile = trail.profile, profile.count > 1 else { return nil }
        let points = GeoLine.sampled(trail.points, count: profile.count)
        guard points.count == profile.count,
              let low = profile.indices.min(by: { profile[$0] < profile[$1] }),
              let high = profile.indices.max(by: { profile[$0] < profile[$1] }),
              profile[high] - profile[low] >= leastGain else { return nil }
        let range = min(low, high)...max(low, high)
        let along = GeoLine.length(Array(points[range]))
        guard along >= 100 else { return nil }
        var start = points[low], top = points[high]
        start.elevation = profile[low]
        top.elevation = profile[high]
        return TimedClimb(start: start, top: top, metres: along, gain: profile[high] - profile[low])
    }

    static func qualifies(_ trail: Trail) -> Bool {
        boardRef(trail) != nil && of(trail) != nil
    }

    /// The server's name for the board: the OpenStreetMap way or relation.
    public static func boardRef(_ trail: Trail) -> String? { boardRef(id: trail.id) }

    /// The trail's board on the website, read signed in.
    public static func webBoard(_ trail: Trail) -> URL? {
        guard boardRef(trail) != nil else { return nil }
        let slug = trail.name.lowercased().map { $0.isLetter && $0.isASCII || $0.isNumber && $0.isASCII ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-").prefix(80)
        let path = trail.id.replacingOccurrences(of: "/", with: "-")
        return URL(string: "https://app.usetotality.com/#/hiking/\(path)" + (slug.isEmpty ? "" : "/\(slug)"))
    }

    public static func boardRef(id: String) -> String? {
        guard id.range(of: #"^(way|relation)/[0-9]{1,15}$"#, options: .regularExpression) != nil else { return nil }
        return "osm:" + id
    }
}

struct NearbyTrailFilter {
    var difficulty: Difficulty?
    var timedOnly = false
    var shortOnly = false
    var offlineOnly = false
    /// Under 5 miles.
    static let shortMetres = 8_046.7

    struct Match: Identifiable {
        let trail: Trail
        let timed: Bool
        var id: String { trail.id }
    }

    func matches(_ nearby: [Trail], saved: [Trail]) -> [Match] {
        nearby.compactMap { trail in
            let kept = saved.first { $0.id == trail.id }
            guard !offlineOnly || kept != nil else { return nil }
            var known = kept ?? trail
            guard !shortOnly || known.metres < Self.shortMetres else { return nil }
            if known.profile == nil, trail.profile != nil {
                known = trail
                known.groupID = kept?.groupID ?? trail.groupID
            }
            guard difficulty == nil || difficulty == known.difficulty else { return nil }
            let timed = TimedClimb.qualifies(known)
            guard !timedOnly || timed else { return nil }
            return Match(trail: known, timed: timed)
        }
    }
}

/// Why a timed climb didn't go on boards. The phone decides these before anything is sent.
public enum NotCounted: String, Codable, Hashable, Sendable {
    /// GPS readings stopped (or the hike was paused) between the start and the top.
    case gap
    /// Faster than a person walks uphill.
    case unlikelySpeed
    /// Trimming each end would leave nothing of the hike.
    case trimmedAway
    /// The hike never reached the top.
    case unfinished
    /// Shorter or lower than the climb other hikers timed on this trail.
    case wrongClimb
    /// The board didn't take it, for a reason that won't change by trying again.
    case rejected

    public var detail: String {
        switch self {
        case .gap: "GPS readings stopped during the timed climb. We saved your hike without a board time."
        case .unlikelySpeed: "That time is faster than a person walks uphill, so it isn't counted."
        case .trimmedAway: "Your trim covers the whole hike, so it stays off boards."
        case .unfinished: "The hike didn't reach the top of the timed climb."
        case .wrongClimb: "Its length or climb doesn't match this trail's timed climb."
        case .rejected: "The board didn't accept this time."
        }
    }
}

/// A hike's "Fastest up" result, kept with the hike.
public struct BoardTime: Codable, Hashable, Sendable {
    public enum Status: Codable, Hashable, Sendable {
        /// Counted and waiting to be sent.
        case waiting
        /// On the server.
        case sent
        /// Counted, but the person kept this hike off boards.
        case keptOff
        case notCounted(NotCounted)
    }

    public var seconds: TimeInterval
    public var metres: Double
    public var gain: Double
    public var status: Status

    public init(seconds: TimeInterval, metres: Double, gain: Double, status: Status) {
        self.seconds = seconds
        self.metres = metres
        self.gain = gain
        self.status = status
    }

    /// The speed check the server makes again: about 9 km/h along the trail, or 1,500 m of climbing an hour.
    public static func isLikely(seconds: TimeInterval, metres: Double, gain: Double) -> Bool {
        seconds >= 60 && metres / seconds <= 2.5 && gain * 3600 / seconds <= 1500
    }
}

/// Times a climb from the fixes a recording takes. Leaving the start is when the clock starts, so waiting at the
/// trailhead costs nothing; reaching the top stops it. A gap of more than a minute, or a pause, spoils it.
public struct ClimbTimer: Sendable, Equatable {
    public let climb: TimedClimb
    public private(set) var leftStartAt: Date?
    public private(set) var reachedTopAt: Date?
    public private(set) var hadGap = false
    private var lastFix: Date?

    public static let longestGap: TimeInterval = 60
    /// A silence counts as a gap only if the hiker moved this far in it. Standing still for a rest sends no
    /// fixes, because the phone only reports a move of 5 m or more.
    public static let gapDistance = 75.0
    private var lastPoint: GeoPoint?

    public init(climb: TimedClimb) { self.climb = climb }

    public mutating func take(_ point: GeoPoint, at time: Date) {
        guard reachedTopAt == nil else { return }
        if leftStartAt != nil, let lastFix, let lastPoint, time.timeIntervalSince(lastFix) > Self.longestGap,
           point.distance(to: lastPoint) > Self.gapDistance {
            hadGap = true
        }
        lastFix = time
        lastPoint = point
        if point.distance(to: climb.start) <= TimedClimb.reach {
            // Still at (or back at) the start: the climb begins from here.
            leftStartAt = time
            hadGap = false
        } else if leftStartAt != nil, point.distance(to: climb.top) <= TimedClimb.reach {
            reachedTopAt = time
        }
    }

    /// A pause between the start and the top spoils the time.
    public mutating func paused() {
        if leftStartAt != nil, reachedTopAt == nil { hadGap = true }
        lastFix = nil
        lastPoint = nil
    }

    /// The result when the hike finishes, or nil if it never started the climb.
    public func result(hikeMetres: Double, trimMetres: Double, include: Bool) -> BoardTime? {
        guard let start = leftStartAt else { return nil }
        guard let top = reachedTopAt else {
            return BoardTime(seconds: 0, metres: climb.metres, gain: climb.gain, status: .notCounted(.unfinished))
        }
        let seconds = top.timeIntervalSince(start).rounded()
        func time(_ status: BoardTime.Status) -> BoardTime {
            BoardTime(seconds: seconds, metres: climb.metres, gain: climb.gain, status: status)
        }
        if hadGap { return time(.notCounted(.gap)) }
        if !BoardTime.isLikely(seconds: seconds, metres: climb.metres, gain: climb.gain) { return time(.notCounted(.unlikelySpeed)) }
        if RankedSettings.remaining(hikeMetres: hikeMetres, trimMetres: trimMetres) == 0 { return time(.notCounted(.trimmedAway)) }
        return time(include ? .waiting : .keptOff)
    }
}

/// Who sees my times.
public enum BoardAudience: String, Codable, CaseIterable, Sendable, Identifiable {
    case everyone = "public", following = "contacts", onlyMe = "private"
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .everyone: "Everyone"
        case .following: "Following"
        case .onlyMe: "Only me"
        }
    }
    public var detail: String {
        switch self {
        case .everyone: "Public · Not encrypted"
        case .following: "People you follow"
        case .onlyMe: "Hidden from other hikers"
        }
    }
}

public struct RankedSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var audience = BoardAudience.onlyMe
    /// 0.25, 0.5 or 1 mile, in metres.
    public var trimMetres = 402

    public static let trims = [402, 805, 1609]
    static func remaining(hikeMetres: Double, trimMetres: Double) -> Double {
        max(0, hikeMetres - 2 * trimMetres)
    }

    public init(enabled: Bool = false, audience: BoardAudience = .onlyMe, trimMetres: Int = 402) {
        self.enabled = enabled
        self.audience = audience
        self.trimMetres = trimMetres
    }
}

public struct BoardEntry: Hashable, Sendable, Identifiable {
    public var rank: Int
    public var timeID: UUID
    public var handle: String
    public var displayName: String?
    public var seconds: Int
    public var mine: Bool
    public var id: UUID { timeID }
    public var name: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(handle)" }

    public init(rank: Int, timeID: UUID, handle: String, displayName: String?, seconds: Int, mine: Bool) {
        self.rank = rank
        self.timeID = timeID
        self.handle = handle
        self.displayName = displayName
        self.seconds = seconds
        self.mine = mine
    }
}

public enum BoardScope: String, CaseIterable, Sendable {
    case everyone, following, group

    public var label: String {
        switch self {
        case .everyone: "Everyone"
        case .following: "Following"
        case .group: "Group"
        }
    }
}

/// Decision A13 (X66): seasonal scoring rules, resetting each UTC calendar quarter.
public enum SeasonDifficulty: String, Codable, Sendable, CaseIterable {
    case easy, moderate, hard, veryHard

    public var multiplier: Double {
        switch self {
        case .easy, .moderate: 1.0
        case .hard: 1.5
        case .veryHard: 2.0
        }
    }

    public init(_ difficulty: Difficulty) {
        switch difficulty {
        case .easy: self = .easy
        case .moderate: self = .moderate
        case .hard: self = .hard
        case .veryHard: self = .veryHard
        }
    }
}

public enum SeasonTier: String, Codable, Sendable, CaseIterable {
    case trailhead, ridge, alpine, summit

    public var name: String {
        switch self {
        case .trailhead: "Trailhead"
        case .ridge: "Ridge"
        case .alpine: "Alpine"
        case .summit: "Summit"
        }
    }

    public static func forPoints(_ points: Double) -> Self {
        switch points {
        case ..<50: .trailhead
        case ..<150: .ridge
        case ..<300: .alpine
        default: .summit
        }
    }
}

public enum SeasonScoring {
    /// 1 pt per km + 1 pt per 10 m gain, ×1.5 hard / ×2 very hard, +25% new trail, half points for repeats.
    public static func points(
        metres: Double, gainMetres: Double, difficulty: SeasonDifficulty, isNewTrail: Bool
    ) -> Double {
        guard metres > 0 || gainMetres > 0 else { return 0 }
        let base = max(0, metres) / 1000.0 + max(0, gainMetres) / 10.0
        let scaled = base * difficulty.multiplier
        let adjusted = isNewTrail ? scaled * 1.25 : scaled * 0.5
        return (adjusted * 100).rounded() / 100
    }
}

/// Decision A14 (X68): private team comparisons share ONLY the encrypted team total, never individual hikes.
public struct TeamScoreTotal: Codable, Equatable, Sendable {
    public let teamID: String
    public let season: String
    public let totalPoints: Double

    public init(teamID: String, season: String, totalPoints: Double) {
        self.teamID = teamID
        self.season = season
        self.totalPoints = (max(0, totalPoints) * 100).rounded() / 100
    }

    /// Combines per-phone totals into one team total without exposing member identities or trails.
    public static func aggregate(teamID: String, season: String, contributions: [Double]) -> Self {
        let sum = contributions.reduce(0) { $0 + max(0, $1) }
        return Self(teamID: teamID, season: season, totalPoints: sum)
    }
}

/// Decision A12 (X62): keeps only entries from members who opted into sharing with the selected group.
public enum GroupBoardFilter {
    public static func filter(_ entries: [BoardEntry], optedInHandles: Set<String>) -> [BoardEntry] {
        let allowed = Set(optedInHandles.map { $0.lowercased() })
        return entries
            .filter { $0.mine || allowed.contains($0.handle.lowercased()) }
            .enumerated()
            .map { index, entry in
                var reranked = entry
                reranked.rank = index + 1
                return reranked
            }
    }
}
public enum FlagReason: String, CaseIterable, Sendable, Identifiable {
    case speed, wrongClimb = "wrong_climb", other
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .speed: "Unlikely walking speed"
        case .wrongClimb: "Wrong climb"
        case .other: "Other issue"
        }
    }
}

public enum BoardError: Error, Equatable, Sendable {
    case offline, notSignedIn, rankedOff, unlikelySpeed, wrongClimb, rejected, tooMany, failed
}

/// Totality's board server. Times are plain on the server, which the screens say.
public protocol HikeBoardService: Sendable {
    func settings() async throws -> RankedSettings
    func save(_ settings: RankedSettings) async throws
    func submit(trailRef: String, season: String, seconds: Int, metres: Int, gain: Int) async throws
    func board(trailRef: String, season: String?, scope: BoardScope) async throws -> [BoardEntry]
    func flag(_ time: UUID, reason: FlagReason) async throws
}

public enum Season {
    /// The day the current quarter is over, like "January 1".
    public static func ends(_ now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        var next = calendar.dateComponents([.year], from: now)
        next.month = (calendar.component(.month, from: now) - 1) / 3 * 3 + 4
        next.day = 1
        guard let day = calendar.date(from: next) else { return "" }
        var style = Date.FormatStyle.dateTime.month(.wide).day()
        style.timeZone = calendar.timeZone
        return day.formatted(style)
    }

    /// What people call the current quarter.
    public static func name(_ now: Date) -> String {
        ["winter", "spring", "summer", "fall"][(Int(current(now).suffix(1)) ?? 1) - 1]
    }

    /// The current season's name on the server: a calendar quarter in UTC, like "2026-Q4".
    public static func current(_ now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month], from: now)
        return "\(parts.year ?? 2026)-Q\(((parts.month ?? 1) - 1) / 3 + 1)"
    }
}

extension HikeUnits {
    /// A climb time as a clock: 28:16, or 1:04:09 past an hour.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
