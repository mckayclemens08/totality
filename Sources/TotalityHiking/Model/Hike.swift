import Foundation
import TotalityCore

/// One hike recorded on this iPhone. Sealed with the content key and synced across devices.
public struct Hike: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var startedAt: Date
    public var endedAt: Date
    /// Last edit time (for sync conflict resolution). Nil for hikes saved before sync.
    public var updatedAt: Date?
    /// Time spent moving, leaving out pauses.
    public var seconds: TimeInterval
    /// Each stretch between pauses, as points about 5 m or more apart.
    public var segments: [[GeoPoint]]
    /// The OpenStreetMap trail it was started from, if any.
    public var trailID: String?
    public var scoringDifficulty: SeasonDifficulty?
    public var recordedRoute: String?

    public var effectiveUpdatedAt: Date { updatedAt ?? endedAt }

    var routeKey: String? {
        if let trailID { return trailID }
        if let recordedRoute { return recordedRoute }
        guard let start = points.first, let end = points.last else { return nil }
        let ends = [start, end].map { "\(Int(($0.latitude * 1000).rounded())),\(Int(($0.longitude * 1000).rounded()))" }
        return ends.sorted().joined(separator: "/") + "/\(Int((metres / 100).rounded()))"
    }
    /// Its "Fastest up" result, when it was recorded in Totality on a trail with a timed climb.
    public var boardTime: BoardTime?

    public init(
        id: UUID = UUID(), title: String, startedAt: Date, endedAt: Date, seconds: TimeInterval,
        segments: [[GeoPoint]], trailID: String? = nil, updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.updatedAt = updatedAt
        self.seconds = seconds
        self.segments = segments
        self.trailID = trailID
    }

    public var points: [GeoPoint] { segments.flatMap { $0 } }
    public var metres: Double { segments.reduce(0) { $0 + GeoLine.length($1) } }
    public var climb: Double { segments.reduce(0) { $0 + GeoLine.climb($1.compactMap(\.elevation)) } }
    public var highest: Double? { points.compactMap(\.elevation).max() }

    /// How the hike is named in a `ContentRef`, which is how another module hears of it.
    public var ref: ContentRef {
        ContentRef(module: .hiking, kind: .hike, id: id, keyRef: .crk(objectID: id), preview: .init(title: title))
    }

    /// What a Social post about the hike says, before the person changes it.
    public func postBody(units: HikeUnits) -> String {
        "\(units.distance(metres)) · \(units.climb(climb)) · \(HikeUnits.shortDuration(seconds)). #hiking"
    }

    func messageShare(units: HikeUnits) -> ShareRequest {
        let summary = "\(units.distance(metres)) · \(units.climb(climb)) climb · \(HikeUnits.shortDuration(seconds)) moving"
        return ShareRequest(
            module: .hiking, kind: .hike, title: title, summary: summary,
            disclosure: "Hike summary only. Your GPS track and saved hikes stay private."
        )
    }
}

/// Builds a hike from the iPhone's location fixes while recording. Fixes vaguer than 30 m are dropped, and a
/// fix less than 5 m from the last one is skipped, so standing still adds nothing.
public struct TrackBuilder: Sendable, Equatable {
    public static let worstAccuracy = 30.0
    public static let spacing = 5.0

    public private(set) var segments: [[GeoPoint]] = [[]]
    public private(set) var movingSeconds: TimeInterval = 0
    public private(set) var isPaused = false
    private var lastTime: Date?
    public private(set) var lastFix: GeoPoint?
    /// When the last good fix came in, kept through pauses.
    public private(set) var lastFixAt: Date?

    public init() {}

    public init(segments: [[GeoPoint]], movingSeconds: TimeInterval, isPaused: Bool) {
        self.segments = segments.isEmpty ? [[]] : segments
        self.movingSeconds = max(0, movingSeconds)
        self.isPaused = isPaused
        self.lastFix = self.segments.reversed().lazy.compactMap(\.last).first
    }

    #if DEBUG
    /// A sample walk has just had a fix.
    mutating func markDebugFix(at time: Date) { lastFixAt = time }
    #endif

    /// Takes one fix. Returns whether it was kept.
    @discardableResult
    public mutating func add(_ point: GeoPoint, accuracy: Double, at time: Date) -> Bool {
        guard !isPaused, accuracy >= 0, accuracy <= Self.worstAccuracy, point.isValid else { return false }
        if let lastTime { movingSeconds += max(0, min(time.timeIntervalSince(lastTime), 60)) }
        lastTime = time
        lastFix = point
        lastFixAt = time
        if let previous = segments[segments.count - 1].last, previous.distance(to: point) < Self.spacing { return false }
        segments[segments.count - 1].append(point)
        return true
    }

    public mutating func pause() {
        isPaused = true
        lastTime = nil
    }

    /// Carries on in a new stretch, so the line doesn't jump across where the person went while paused.
    public mutating func resume() {
        guard isPaused else { return }
        isPaused = false
        if !(segments.last?.isEmpty ?? true) { segments.append([]) }
    }

    public var kept: [[GeoPoint]] { segments.filter { $0.count > 1 } }
    public var metres: Double { kept.reduce(0) { $0 + GeoLine.length($1) } }
    public var climb: Double { kept.reduce(0) { $0 + GeoLine.climb($1.compactMap(\.elevation)) } }
}

/// An in-progress hike saved sealed on this iPhone while walking so a crash or flat battery loses under a
/// minute (GAP-75). Device-only: removed when the hike finishes or is discarded.
public struct RecordingDraft: Codable, Equatable, Sendable {
    public var id: UUID
    public var startedAt: Date
    public var updatedAt: Date
    public var trail: Trail?
    public var segments: [[GeoPoint]]
    public var movingSeconds: TimeInterval
    public var isPaused: Bool
    public var includeOnBoards: Bool

    public init(
        id: UUID = UUID(),
        startedAt: Date,
        updatedAt: Date = Date(),
        trail: Trail? = nil,
        segments: [[GeoPoint]],
        movingSeconds: TimeInterval,
        isPaused: Bool = false,
        includeOnBoards: Bool = false
    ) {
        self.id = id
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.trail = trail
        self.segments = segments
        self.movingSeconds = movingSeconds
        self.isPaused = isPaused
        self.includeOnBoards = includeOnBoards
    }

    public var title: String { trail?.name ?? "Hike" }
    public var kept: [[GeoPoint]] { segments.filter { $0.count > 1 } }
    public var metres: Double { kept.reduce(0) { $0 + GeoLine.length($1) } }
}
