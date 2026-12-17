import Foundation

/// Ranked hiking (step 6 mockup): settings, sending counted times and reading boards.
extension HikingModel {
    public enum RankedError: Equatable { case offline, notSignedIn, failed }

    /// Reads ranked settings from the server. Returns what went wrong, if anything.
    @discardableResult
    public func loadRanked() async -> RankedError? {
        guard let boards else { return .notSignedIn }
        do {
            ranked = try await boards.settings()
            await sendWaitingTimes()
            return nil
        } catch {
            return Self.rankedError(error)
        }
    }

    /// Saves ranked settings. Times already sent follow a change of audience.
    @discardableResult
    public func saveRanked(_ settings: RankedSettings) async -> RankedError? {
        guard let boards else { return .notSignedIn }
        do {
            try await boards.save(settings)
            ranked = settings
            if settings.enabled { await sendWaitingTimes() }
            return nil
        } catch {
            return Self.rankedError(error)
        }
    }

    /// Sends every counted time still waiting. One that fails stays waiting for next time.
    public func sendWaitingTimes() async {
        guard let boards, ranked?.enabled == true else { return }
        for hike in hikes where hike.boardTime?.status == .waiting {
            guard let time = hike.boardTime, let trailID = hike.trailID,
                  let ref = TimedClimb.boardRef(id: trailID) else { continue }
            var status: BoardTime.Status?
            do {
                try await boards.submit(trailRef: ref, seconds: Int(time.seconds), metres: Int(time.metres), gain: Int(time.gain))
                status = .sent
            } catch BoardError.unlikelySpeed {
                status = .notCounted(.unlikelySpeed)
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
        return (saved + nearby).filter { TimedClimb.of($0) != nil && TimedClimb.boardRef($0) != nil && seen.insert($0.id).inserted }
    }

    /// Your best time up a trail, from hikes on this phone.
    public func personalBest(on trail: Trail) -> TimeInterval? {
        hikes.filter { $0.trailID == trail.id }.compactMap { hike -> TimeInterval? in
            guard let time = hike.boardTime, time.seconds > 0 else { return nil }
            if case .notCounted = time.status { return nil }
            return time.seconds
        }.min()
    }

    public func board(for trail: Trail, allTime: Bool, scope: BoardScope) async throws -> [BoardEntry] {
        guard let boards else { throw BoardError.notSignedIn }
        guard let ref = TimedClimb.boardRef(trail) else { return [] }
        return try await boards.board(trailRef: ref, season: allTime ? nil : Season.current(now()), scope: scope)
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

    static func rankedError(_ error: any Error) -> RankedError {
        switch error as? BoardError {
        case .offline: .offline
        case .notSignedIn: .notSignedIn
        default: .failed
        }
    }
}
