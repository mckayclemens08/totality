import Foundation
import Testing
@testable import TotalityHiking

@Suite("Ranked hiking rules (A11–A14)")
struct DecisionBatch6Tests {
    @Test func recordedDifficultyAndRouteSurviveReload() throws {
        let grade = try #require(Difficulty(sacScale: "difficult_alpine_hiking"))
        var hike = Hike(title: "Ridge", startedAt: .now, endedAt: .now, seconds: 600,
                        segments: [[GeoPoint(latitude: 40, longitude: -111), GeoPoint(latitude: 40.01, longitude: -111)]])
        hike.scoringDifficulty = SeasonDifficulty(grade)
        hike.recordedRoute = hike.routeKey
        let saved = try JSONDecoder().decode(Hike.self, from: JSONEncoder().encode(hike))
        hike.id = UUID()
        hike.recordedRoute = nil
        #expect(saved.scoringDifficulty?.multiplier == 2)
        #expect(saved.recordedRoute != nil && saved.recordedRoute == hike.routeKey)
    }

    @Test func seasonScoringFollowsApprovedFormulaAndTiers() {
        // 10 km + 500 m gain => 10 + 50 = 60 base.
        #expect(SeasonScoring.points(metres: 10_000, gainMetres: 500, difficulty: .moderate, isNewTrail: true) == 75)
        #expect(SeasonScoring.points(metres: 10_000, gainMetres: 500, difficulty: .moderate, isNewTrail: false) == 30)
        // Hard = 1.5x, Very hard = 2x.
        #expect(SeasonScoring.points(metres: 10_000, gainMetres: 500, difficulty: .hard, isNewTrail: true) == 112.5)
        #expect(SeasonScoring.points(metres: 10_000, gainMetres: 500, difficulty: .veryHard, isNewTrail: true) == 150)
        #expect(SeasonScoring.points(metres: 10_000, gainMetres: 500, difficulty: .veryHard, isNewTrail: false) == 60)

        #expect(SeasonTier.forPoints(25) == .trailhead)
        #expect(SeasonTier.forPoints(75) == .ridge)
        #expect(SeasonTier.forPoints(160) == .alpine)
        #expect(SeasonTier.forPoints(320) == .summit)
    }

    @MainActor @Test func pickerOnlyOffersServerBoards() {
        #expect(TrailBoardView.scopes == [.everyone, .following])
    }

    @Test func groupBoardFilterIncludesOnlyOptedInMembersAndSelf() {
        let entries = [
            BoardEntry(rank: 1, timeID: UUID(), handle: "alice", displayName: "Alice", seconds: 1200, mine: false),
            BoardEntry(rank: 2, timeID: UUID(), handle: "bob", displayName: "Bob", seconds: 1300, mine: false),
            BoardEntry(rank: 3, timeID: UUID(), handle: "mckay", displayName: "McKay", seconds: 1400, mine: true),
        ]
        let filtered = GroupBoardFilter.filter(entries, optedInHandles: ["Alice"])
        #expect(filtered.map(\.handle) == ["alice", "mckay"])
        #expect(filtered.map(\.rank) == [1, 2])
    }

    @Test func teamTotalSharesOnlyAggregatedScore() throws {
        let total = TeamScoreTotal.aggregate(teamID: "wasatch", season: "2026-Q4", contributions: [75, 112.5, -5])
        #expect(total.totalPoints == 187.5)
        let json = String(decoding: try JSONEncoder().encode(total), as: UTF8.self)
        #expect(!json.contains("trail"))
        #expect(!json.contains("route"))
        #expect(!json.contains("handle"))
    }
}
