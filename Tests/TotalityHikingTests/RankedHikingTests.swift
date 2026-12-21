import Foundation
import Testing
import TotalityCore
@testable import TotalityHiking

/// Ranked hiking: timed climbs, the climb timer, and what's sent to boards.
@MainActor
@Suite struct RankedHikingTests {
    /// 1,000 m north climbing 200 m, as a trail with a 101-point profile.
    func climbTrail(id: String = "way/123") -> Trail {
        let line = walk(points: 101, step: 10, rise: 2)
        return Trail(id: id, name: "Mount Sanitas", lines: [line], profile: line.compactMap(\.elevation))
    }

    final class FakeBoards: HikeBoardService, @unchecked Sendable {
        var stored = RankedSettings()
        var sent: [(String, Int, Int, Int)] = []
        var refuse: BoardError?
        var entries: [BoardEntry] = []
        var flags: [(UUID, FlagReason)] = []
        func settings() async throws -> RankedSettings { if let refuse { throw refuse }; return stored }
        func save(_ settings: RankedSettings) async throws { if let refuse { throw refuse }; stored = settings }
        func submit(trailRef: String, season: String, seconds: Int, metres: Int, gain: Int) async throws {
            if let refuse { throw refuse }
            sent.append((trailRef, seconds, metres, gain))
        }
        func board(trailRef: String, season: String?, scope: BoardScope) async throws -> [BoardEntry] {
            if let refuse { throw refuse }
            return entries
        }
        func flag(_ time: UUID, reason: FlagReason) async throws { flags.append((time, reason)) }
    }

    @Test func trimPreviewUsesBothEndsAndNeverShowsNegativeDistance() {
        let miles = HikeUnits(metric: false)
        #expect(miles.trimDistance(402) == 0.25.formatted() + " mi")
        #expect(miles.trimDistance(1609) == "1 mi")
        #expect(miles.distance(RankedSettings.remaining(hikeMetres: 3.2 * 1609.344, trimMetres: 805)) == "2.2 mi")
        #expect(RankedSettings.remaining(hikeMetres: 804, trimMetres: 402) == 0)
        #expect(RankedSettings.remaining(hikeMetres: 803, trimMetres: 402) == 0)
        #expect(RankedSettings.remaining(hikeMetres: 805, trimMetres: 402) == 1)
    }

    @Test func nearbyFiltersCombineAndResetWithoutAddingDistantSavedTrails() {
        var saved = climbTrail()
        saved.sacScale = "demanding_mountain_hiking"
        var nearby = saved
        nearby.profile = nil
        let trails = [nearby, climbTrail(id: "imported/abc")]
        let kept = [saved, climbTrail(id: "way/456")]
        var filter = NearbyTrailFilter(difficulty: .easy, timedOnly: true)
        #expect(filter.matches(trails, saved: kept).isEmpty)
        filter.difficulty = .hard
        #expect(filter.matches(trails, saved: kept).map(\.id) == [saved.id])
        filter.difficulty = nil
        #expect(filter.matches(trails, saved: []).isEmpty)
        filter = NearbyTrailFilter()
        #expect(filter.matches(trails, saved: kept).map(\.timed) == [true, false])
    }

    @Test func aTrailWithARealClimbHasATimedClimbFromItsLowestPointToItsHighest() throws {
        let climb = try #require(TimedClimb.of(climbTrail()))
        #expect(climb.gain == 200)
        #expect(abs(climb.metres - 1000) < 5)
        #expect(climb.start.elevation == 1500)
        #expect(TimedClimb.boardRef(climbTrail()) == "osm:way/123")
        let flat = Trail(id: "way/9", name: "Flat", lines: [walk(points: 50)], profile: Array(repeating: 1500, count: 50))
        #expect(TimedClimb.of(flat) == nil)
        #expect(TimedClimb.boardRef(id: "imported/abc") == nil)
        #expect(TimedClimb.webBoard(climbTrail())?.absoluteString == "https://app.usetotality.com/#/hiking/way-123/mount-sanitas")
    }

    @Test func theClockRunsFromLeavingTheStartToReachingTheTop() throws {
        let climb = try #require(TimedClimb.of(climbTrail()))
        var timer = ClimbTimer(climb: climb)
        let start = Date(timeIntervalSince1970: 1_000_000)
        let line = walk(points: 101, step: 10, rise: 2)
        // Waits at the trailhead for five minutes first: that doesn't count.
        timer.take(line[0], at: start)
        timer.take(line[1], at: start.addingTimeInterval(300))
        for (index, point) in line.enumerated().dropFirst(2) { timer.take(point, at: start.addingTimeInterval(300 + Double(index) * 20)) }
        let result = try #require(timer.result(hikeMetres: 1000, trimMetres: 402, include: true))
        #expect(result.status == .waiting)
        // The last fix within 30 m of the start is line[3] (30 m); the first within 30 m of the top is line[97].
        #expect(result.seconds == (97 - 3) * 20)
    }

    @Test func gapsPausesSpeedAndTrimEachKeepATimeOffBoards() throws {
        let climb = try #require(TimedClimb.of(climbTrail()))
        let line = walk(points: 101, step: 10, rise: 2)
        let start = Date(timeIntervalSince1970: 1_000_000)
        func run(step: TimeInterval, gapAt: Int? = nil, pauseAt: Int? = nil, hike: Double = 1000, include: Bool = true) -> BoardTime? {
            var timer = ClimbTimer(climb: climb)
            var clock = start
            for (index, point) in line.enumerated() {
                if index == pauseAt { timer.paused() }
                // Signal lost while walking: ten fixes (100 m) never arrive.
                if let gapAt, (gapAt..<gapAt + 10).contains(index) { clock += step; continue }
                clock += step
                timer.take(point, at: clock)
            }
            return timer.result(hikeMetres: hike, trimMetres: 402, include: include)
        }
        #expect(run(step: 20, gapAt: 50)?.status == .notCounted(.gap))
        // A rest: no fixes for three minutes, but the hiker didn't move, so it still counts.
        var rest = ClimbTimer(climb: climb)
        var clock = start
        for (index, point) in line.enumerated() {
            clock += index == 50 ? 180 : 20
            rest.take(point, at: clock)
        }
        #expect(rest.result(hikeMetres: 1000, trimMetres: 402, include: true)?.status == .waiting)
        #expect(run(step: 20, pauseAt: 50)?.status == .notCounted(.gap))
        #expect(run(step: 1)?.status == .notCounted(.unlikelySpeed))
        #expect(run(step: 20, hike: 700)?.status == .notCounted(.trimmedAway))
        #expect(run(step: 20, include: false)?.status == .keptOff)
        var never = ClimbTimer(climb: climb)
        never.take(line[0], at: start)
        never.take(line[40], at: start + 600)
        #expect(never.result(hikeMetres: 400, trimMetres: 402, include: true)?.status == .notCounted(.unfinished))
        #expect(ClimbTimer(climb: climb).result(hikeMetres: 1000, trimMetres: 402, include: true) == nil)
    }

    @Test func theSpeedCheckMatchesTheServers() {
        #expect(BoardTime.isLikely(seconds: 1800, metres: 3000, gain: 500))
        #expect(!BoardTime.isLikely(seconds: 600, metres: 3000, gain: 100), "5 m/s along the trail")
        #expect(!BoardTime.isLikely(seconds: 600, metres: 1000, gain: 300), "1,800 m an hour of climbing")
        #expect(!BoardTime.isLikely(seconds: 30, metres: 10, gain: 1))
    }

    @Test func seasonsAreCalendarQuarters() {
        #expect(Season.current(Date(timeIntervalSince1970: 1_797_000_000)) == "2026-Q4")
        #expect(Season.current(Date(timeIntervalSince1970: 1_767_225_600)) == "2026-Q1")
        #expect(HikeUnits.clock(1696) == "28:16")
        #expect(HikeUnits.clock(3849) == "1:04:09")
    }

    @Test func aCountedClimbIsSentWhenRankedIsOnAndKeptWhenItIsnt() async throws {
        let location = FakeLocation()
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate()), location: location, units: HikeUnits(metric: true))
        let boards = FakeBoards()
        boards.stored = RankedSettings(enabled: true, audience: .everyone)
        model.boards = boards
        await model.load()
        #expect(await model.loadRanked() == nil)
        model.startRecording(on: climbTrail())
        #expect(model.recording?.includeOnBoards == true)
        let start = Date()
        for (index, point) in walk(points: 101, step: 10, rise: 2).enumerated() { location.send(point, at: start.addingTimeInterval(Double(index) * 20)) }
        let hike = try #require(await model.finish())
        #expect(hike.boardTime?.status == .sent)
        #expect(boards.sent.count == 1)
        #expect(boards.sent.first?.0 == "osm:way/123")
        #expect(boards.sent.first?.3 == 200)
        #expect(model.personalBest(on: climbTrail()) == hike.boardTime?.seconds)

        // Offline: it waits, and goes once the board answers again.
        boards.refuse = .offline
        model.startRecording(on: climbTrail())
        for (index, point) in walk(points: 101, step: 10, rise: 2).enumerated() { location.send(point, at: start.addingTimeInterval(5000 + Double(index) * 20)) }
        let second = try #require(await model.finish())
        #expect(second.boardTime?.status == .waiting)
        boards.refuse = nil
        await model.sendWaitingTimes()
        #expect(model.hikes.first { $0.id == second.id }?.boardTime?.status == .sent)
        #expect(boards.sent.count == 2)
    }

    @Test func withRankedOffNothingIsSentButThePersonalBestCounts() async throws {
        let location = FakeLocation()
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate()), location: location, units: HikeUnits(metric: true))
        let boards = FakeBoards()
        model.boards = boards
        await model.load()
        await model.loadRanked()
        model.startRecording(on: climbTrail())
        #expect(model.recording?.includeOnBoards == false)
        model.setIncludeOnBoards(true)
        #expect(model.recording?.includeOnBoards == false, "can't include a hike while ranked is off")
        let start = Date()
        for (index, point) in walk(points: 101, step: 10, rise: 2).enumerated() { location.send(point, at: start.addingTimeInterval(Double(index) * 20)) }
        let hike = try #require(await model.finish())
        #expect(hike.boardTime?.status == .keptOff)
        #expect(boards.sent.isEmpty)
        #expect(model.personalBest(on: climbTrail()) != nil)
    }

    @Test func theServerRefusingASpeedMarksTheHikeNotCounted() async throws {
        let location = FakeLocation()
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate()), location: location, units: HikeUnits(metric: true))
        let boards = FakeBoards()
        boards.stored = RankedSettings(enabled: true)
        model.boards = boards
        await model.load()
        await model.loadRanked()
        model.startRecording(on: climbTrail())
        boards.refuse = .unlikelySpeed
        let start = Date()
        for (index, point) in walk(points: 101, step: 10, rise: 2).enumerated() { location.send(point, at: start.addingTimeInterval(Double(index) * 20)) }
        let hike = try #require(await model.finish())
        #expect(hike.boardTime?.status == .notCounted(.unlikelySpeed))
    }

    @Test func boardsAndFlagsGoThroughTheService() async throws {
        let model = HikingModel(log: nil, location: nil)
        let boards = FakeBoards()
        let entry = BoardEntry(rank: 1, timeID: UUID(), handle: "jordan", displayName: "Jordan Lee", seconds: 1696, mine: false)
        boards.entries = [entry]
        model.boards = boards
        #expect(try await model.board(for: climbTrail(), allTime: false, scope: .everyone) == [entry])
        #expect(await model.flag(entry, reason: .speed))
        #expect(boards.flags.first?.1 == .speed)
        boards.refuse = .offline
        await #expect(throws: BoardError.offline) { try await model.board(for: climbTrail(), allTime: true, scope: .following) }
    }

    @Test func refusalsAreReadFromTheServersMessage() {
        func body(_ message: String) -> Data { Data(#"{"message":"\#(message)"}"#.utf8) }
        #expect(RestHikeBoards.error(status: 400, data: body("unlikely speed")) == .unlikelySpeed)
        #expect(RestHikeBoards.error(status: 400, data: body("ranked is off")) == .rankedOff)
        #expect(RestHikeBoards.error(status: 400, data: body("too many times")) == .tooMany)
        #expect(RestHikeBoards.error(status: 401, data: Data()) == .notSignedIn)
        #expect(RestHikeBoards.error(status: 400, data: body("not signed in")) == .notSignedIn)
        #expect(RestHikeBoards.error(status: 400, data: body("wrong climb")) == .wrongClimb)
        #expect(RestHikeBoards.error(status: 400, data: body("wrong season")) == .rejected)
        #expect(RestHikeBoards.error(status: 400, data: Data(#"{"code":"23514","message":"violates check"}"#.utf8)) == .rejected)
    }
}

/// Two accounts against one board server that keeps the migration's rules: an audience per person, one day
/// before a time shows, best time per person, and only people the owner follows for "Following".
@MainActor
@Suite struct RankedTwoUserTests {
    final class Server: @unchecked Sendable {
        struct Row { var id = UUID(); var owner: String; var trail: String; var seconds: Int; var visibleAt: Date }
        private let lock = NSLock()
        private var _settings: [String: RankedSettings] = [:]
        private var _rows: [Row] = []
        private var _follows: Set<[String]> = []
        private var _now = Date(timeIntervalSince1970: 1_797_000_000)

        var settings: [String: RankedSettings] {
            get { lock.withLock { _settings } }
            set { lock.withLock { _settings = newValue } }
        }
        var rows: [Row] {
            get { lock.withLock { _rows } }
            set { lock.withLock { _rows = newValue } }
        }
        var follows: Set<[String]> {
            get { lock.withLock { _follows } }
            set { lock.withLock { _follows = newValue } }
        }
        var now: Date {
            get { lock.withLock { _now } }
            set { lock.withLock { _now = newValue } }
        }

        func setting(for user: String) -> RankedSettings { lock.withLock { _settings[user] ?? RankedSettings() } }
        func saveSetting(_ value: RankedSettings, for user: String) { lock.withLock { _settings[user] = value } }
        func addRow(_ row: Row) { lock.withLock { _rows.append(row) } }
        func currentNow() -> Date { lock.withLock { _now } }
        func isFollowing(_ pair: [String]) -> Bool { lock.withLock { _follows.contains(pair) } }

        func client(_ me: String) -> Client { Client(server: self, me: me) }

        func board(_ trail: String, viewer: String) -> [BoardEntry] {
            let (rows, settings, follows, now) = lock.withLock { (_rows, _settings, _follows, _now) }
            let visible = rows.filter { row in
                guard row.trail == trail else { return false }
                if row.owner == viewer { return true }
                guard row.visibleAt <= now else { return false }
                switch settings[row.owner]?.audience ?? .onlyMe {
                case .everyone: return true
                case .following: return follows.contains([row.owner, viewer])
                case .onlyMe: return false
                }
            }
            let best = Dictionary(grouping: visible, by: \.owner).compactMap { $0.value.min { $0.seconds < $1.seconds } }
                .sorted { $0.seconds < $1.seconds }
            return best.enumerated().map {
                BoardEntry(rank: $0.offset + 1, timeID: $0.element.id, handle: $0.element.owner, displayName: nil,
                           seconds: $0.element.seconds, mine: $0.element.owner == viewer)
            }
        }
    }

    struct Client: HikeBoardService {
        let server: Server
        let me: String
        func settings() async throws -> RankedSettings { server.setting(for: me) }
        func save(_ settings: RankedSettings) async throws { server.saveSetting(settings, for: me) }
        func submit(trailRef: String, season: String, seconds: Int, metres: Int, gain: Int) async throws {
            guard server.setting(for: me).enabled else { throw BoardError.rankedOff }
            server.addRow(.init(owner: me, trail: trailRef, seconds: seconds, visibleAt: server.now.addingTimeInterval(86_400)))
        }
        func board(trailRef: String, season: String?, scope: BoardScope) async throws -> [BoardEntry] {
            server.board(trailRef, viewer: me).filter { scope == .everyone || $0.mine || server.isFollowing([me, $0.handle]) }
        }
        func flag(_ time: UUID, reason: FlagReason) async throws {}
    }

    func hiker(_ server: Server, _ name: String) throws -> (HikingModel, FakeLocation) {
        let location = FakeLocation()
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate()), location: location, units: HikeUnits(metric: true))
        model.boards = server.client(name)
        return (model, location)
    }

    func climb(_ model: HikingModel, _ location: FakeLocation, every step: TimeInterval) async throws -> Hike {
        let line = walk(points: 101, step: 10, rise: 2)
        model.startRecording(on: Trail(id: "way/123", name: "Mount Sanitas", lines: [line], profile: line.compactMap(\.elevation)))
        let start = Date()
        for (index, point) in line.enumerated() { location.send(point, at: start.addingTimeInterval(Double(index) * step)) }
        return try #require(await model.finish())
    }

    @Test("A public time shows on the other account's board a day later; an Only me time never does")
    func publicAndPrivate() async throws {
        let server = Server()
        let (ana, anaPhone) = try hiker(server, "ana")
        let (jordan, jordanPhone) = try hiker(server, "jordan")
        await ana.load(); await jordan.load()
        #expect(await ana.saveRanked(RankedSettings(enabled: true, audience: .everyone)) == nil)
        #expect(await jordan.saveRanked(RankedSettings(enabled: true, audience: .onlyMe)) == nil)
        let anaHike = try await climb(ana, anaPhone, every: 20)
        _ = try await climb(jordan, jordanPhone, every: 18)
        let trail = Trail(id: "way/123", name: "Mount Sanitas", lines: [])

        #expect(try await jordan.board(for: trail, allTime: true, scope: .everyone).map(\.handle) == ["jordan"])
        server.now += 86_401
        let board = try await jordan.board(for: trail, allTime: true, scope: .everyone)
        #expect(board.map(\.handle) == ["jordan", "ana"])
        #expect(board.last?.seconds == Int(anaHike.boardTime?.seconds ?? 0))
        #expect(try await ana.board(for: trail, allTime: true, scope: .everyone).map(\.handle) == ["ana"])
    }

    @Test("Following shows a time only to people its owner follows")
    func following() async throws {
        let server = Server()
        let (ana, anaPhone) = try hiker(server, "ana")
        let (jordan, _) = try hiker(server, "jordan")
        await ana.load(); await jordan.load()
        #expect(await ana.saveRanked(RankedSettings(enabled: true, audience: .following)) == nil)
        _ = try await climb(ana, anaPhone, every: 20)
        server.now += 86_401
        let trail = Trail(id: "way/123", name: "Mount Sanitas", lines: [])
        #expect(try await jordan.board(for: trail, allTime: true, scope: .everyone).isEmpty)
        server.follows.insert(["ana", "jordan"])
        #expect(try await jordan.board(for: trail, allTime: true, scope: .everyone).map(\.handle) == ["ana"])
    }

    @Test("Two-user live: ranked boards", .disabled("Waits for the second account and the server migration."))
    func live() {}
}

@MainActor
@Suite struct RankedSettingsCacheTests {
    @Test func settingsAreKeptOnThePhoneAndHoldOffline() async throws {
        let defaults = try #require(UserDefaults(suiteName: "ranked-test-\(UUID().uuidString)"))
        let boards = RankedHikingTests.FakeBoards()
        boards.stored = RankedSettings(enabled: true, audience: .everyone, trimMetres: 1609)
        let first = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate()), location: nil)
        first.boards = boards
        first.rankedDefaults = defaults
        #expect(await first.loadRanked() == nil)

        let offline = RankedHikingTests.FakeBoards()
        offline.refuse = .offline
        let second = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate()), location: nil)
        second.boards = offline
        second.rankedDefaults = defaults
        await second.load()
        #expect(second.ranked?.trimMetres == 1609)
        #expect(second.shareTrim == 1609)
    }

    @Test func aTrimmedAwayClimbStillCountsAsAPersonalBest() async throws {
        let model = HikingModel(log: nil, location: nil)
        var hike = Hike(title: "Short", startedAt: Date(), endedAt: Date(), seconds: 900, segments: [], trailID: "way/123")
        hike.boardTime = BoardTime(seconds: 600, metres: 450, gain: 120, status: .notCounted(.trimmedAway))
        model.hikes = [hike]
        #expect(model.personalBest(on: Trail(id: "way/123", name: "x", lines: [])) == 600)
    }
}
