import Foundation

/// Ranked hiking (step 6 mockup): settings, sending counted times and reading boards.
extension HikingModel {
    public enum RankedError: Equatable, Sendable { case offline, notSignedIn, failed }

    /// Reads ranked settings from the server. Returns what went wrong, if anything.
    @discardableResult
    public func loadRanked() async -> RankedError? {
        guard let boards else { return .notSignedIn }
        do {
            ranked = try await boards.settings()
            keepRanked()
            await sendWaitingTimes()
            return nil
        } catch {
            return Self.rankedError(error)
        }
    }

    /// Saves ranked settings. Times already sent follow a change of audience.
    @discardableResult
    public func saveRanked(_ settings: RankedSettings) async -> RankedError? {
        // Times take the audience with them, so off also means nobody else sees the ones already sent.
        var settings = settings
        if !settings.enabled { settings.audience = .onlyMe }
        guard let boards else { return .notSignedIn }
        do {
            try await boards.save(settings)
            ranked = settings
            keepRanked()
            if settings.enabled { await sendWaitingTimes() }
            return nil
        } catch {
            return Self.rankedError(error)
        }
    }

    /// Sends every counted time still waiting. One that fails stays waiting for next time.
    public func sendWaitingTimes() async {
        guard let boards, ranked?.enabled == true, !sendingTimes else { return }
        sendingTimes = true
        defer { sendingTimes = false }
        for hike in hikes where hike.boardTime?.status == .waiting {
            guard let time = hike.boardTime, let trailID = hike.trailID,
                  let ref = TimedClimb.boardRef(id: trailID) else { continue }
            var status: BoardTime.Status?
            do {
                try await boards.submit(
                    trailRef: ref, season: Season.current(hike.endedAt), seconds: Int(time.seconds),
                    metres: Int(time.metres), gain: Int(time.gain)
                )
                status = .sent
            } catch BoardError.unlikelySpeed {
                status = .notCounted(.unlikelySpeed)
            } catch BoardError.wrongClimb {
                status = .notCounted(.wrongClimb)
            } catch BoardError.rejected {
                status = .notCounted(.rejected)
            } catch BoardError.rankedOff {
                status = .keptOff
            } catch {
                status = nil
            }
            guard let status, let index = hikes.firstIndex(where: { $0.id == hike.id }) else { continue }
            hikes[index].boardTime?.status = status
            try? await log?.save(hikes[index])
        }
    }

    /// Trails with a timed climb, from saved trails first, then nearby.
    public var timedClimbs: [Trail] {
        var seen = Set<String>()
        return (saved + nearby).filter { TimedClimb.qualifies($0) && seen.insert($0.id).inserted }
    }

    /// Your best time up a trail, from hikes on this phone.
    public func personalBest(on trail: Trail) -> TimeInterval? {
        hikes.filter { $0.trailID == trail.id }.compactMap { hike -> TimeInterval? in
            guard let time = hike.boardTime, time.seconds > 0 else { return nil }
            // A trimmed-away hike's climb was still timed properly; only its board entry was left off.
            if case .notCounted(let reason) = time.status, reason != .trimmedAway { return nil }
            return time.seconds
        }.min()
    }

    public func board(
        for trail: Trail, allTime: Bool, scope: BoardScope, groupOptedIn: Set<String> = []
    ) async throws -> [BoardEntry] {
        #if DEBUG
        if let debugBoard { return debugBoard }
        #endif
        guard let boards else { throw BoardError.notSignedIn }
        guard let ref = TimedClimb.boardRef(trail) else { return [] }
        // The server never hears of the group: everyone's times are read, and filtered here.
        let entries = try await boards.board(trailRef: ref, season: allTime ? nil : Season.current(now()), scope: scope == .group ? .everyone : scope)
        if scope == .group {
            return GroupBoardFilter.filter(entries, optedInHandles: groupOptedIn)
        }
        return entries
    }

    /// Decision A13 (X66): computes this phone's season points and tier locally, resetting every UTC quarter.
    public func seasonSummary(for season: String? = nil) -> (season: String, points: Double, tier: SeasonTier) {
        let target = season ?? Season.current(now())
        var seenTrails = Set<String>()
        let ordered = hikes.filter { Season.current($0.endedAt) == target }.sorted { $0.endedAt < $1.endedAt }
        var total: Double = 0
        for hike in ordered {
            let isNew = hike.routeKey.map { seenTrails.insert($0).inserted } ?? false
            let difficulty = hike.scoringDifficulty
                ?? (saved + nearby).first(where: { $0.id == hike.trailID }).map { SeasonDifficulty($0.difficulty) }
                ?? SeasonDifficulty(Difficulty(metres: hike.metres, climb: hike.climb))
            total += SeasonScoring.points(
                metres: hike.metres,
                gainMetres: hike.climb,
                difficulty: difficulty,
                isNewTrail: isNew
            )
        }
        let rounded = (total * 100).rounded() / 100
        return (target, rounded, SeasonTier.forPoints(rounded))
    }

    /// Decision A14 (X68): builds a shareable team total containing only the summed season score.
    public func teamScoreTotal(teamID: String, season: String? = nil, peerTotals: [Double] = []) -> TeamScoreTotal {
        let own = seasonSummary(for: season)
        return TeamScoreTotal.aggregate(teamID: teamID, season: own.season, contributions: [own.points] + peerTotals)
    }

    public func flag(_ entry: BoardEntry, reason: FlagReason) async -> Bool {
        guard let boards else { return false }
        do {
            try await boards.flag(entry.timeID, reason: reason)
            notice = "Report sent for review"
            return true
        } catch {
            notice = "The report didn't send. Try again."
            return false
        }
    }

    /// Keeps ranked settings on this iPhone, so the trim and "Include on boards" hold offline and after a relaunch.
    func keepRanked() {
        guard let rankedDefaults, let ranked, let data = try? JSONEncoder().encode(ranked) else { return }
        rankedDefaults.set(data, forKey: Self.rankedKey)
    }

    func restoreRanked() {
        guard ranked == nil, let data = rankedDefaults?.data(forKey: Self.rankedKey),
              let kept = try? JSONDecoder().decode(RankedSettings.self, from: data) else { return }
        ranked = kept
    }

    static let rankedKey = "hiking.ranked"

    /// Everything a board submission stores with the account: what `submit` sends, and the day it arrives.
    static let boardSends = "the climb's time, distance and height gain, the trail, the season and the day sent"

    static func rankedError(_ error: any Error) -> RankedError {
        switch error as? BoardError {
        case .offline: .offline
        case .notSignedIn: .notSignedIn
        default: .failed
        }
    }
}
