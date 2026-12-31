import Foundation
import Testing
import TotalityCore
@testable import TotalityHiking

@MainActor
private final class FakeGroups: GroupHiking {
    var people: Set<String> = ["me", "dana"]
    var records: [String: HikingRecord] = [:]
    var posts: [HikingRecord] = []
    var events: [(EventPlan, UUID, String)] = []
    var offline = false

    func hikingGroups() async -> [HikingGroup]? {
        [HikingGroup(room: "!crew", name: "Trail Crew", people: people, me: "me", records: records, canAddEvents: true)]
    }
    func postHikingRecord(_ record: HikingRecord, to room: String) async throws {
        if offline { throw SharedRoomError.unavailable("Offline") }
        posts.append(record)
        records["me"] = record
    }
    func makeGroupEvent(_ plan: EventPlan, id: UUID, in room: String) async throws { events.append((plan, id, room)) }
}

@MainActor
@Suite("Hiking: group boards and totals")
struct HikingGroupTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func hike(_ metres: Double, at date: Date) -> Hike {
        Hike(title: "Lake Blanche", startedAt: date.addingTimeInterval(-3600), endedAt: date, seconds: 3600,
             segments: [[GeoPoint(latitude: 40.6, longitude: -111.7, elevation: 2000),
                         GeoPoint(latitude: 40.6 + metres / 111_195, longitude: -111.7, elevation: 2100)]])
    }

    private func model(_ groups: FakeGroups) async throws -> HikingModel {
        let time = now
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try .generate()), location: nil, units: HikeUnits(metric: false), now: { time })
        model.phase = .ready
        model.groupHiking = groups
        await model.loadHikingGroups()
        return model
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("Nothing is posted until it's turned on, then again when hikes change, and off takes it back")
    func onlyWhenOn() async throws {
        let groups = FakeGroups()
        let model = try await model(groups)
        model.hikes = [hike(1609.344, at: now)]
        await model.loadHikingGroups()
        #expect(groups.posts.isEmpty)

        #expect(await model.setSharesTotals(true, with: "!crew"))
        let first = try #require(groups.posts.last)
        #expect(!first.onBoard && first.season == Season.current(now) && abs(first.miles - 1) < 0.05 && first.feet == 328)

        model.hikes.append(hike(1609.344, at: now.addingTimeInterval(-7200)))
        try await wait { groups.posts.count == 2 }
        #expect(abs((groups.posts.last?.miles ?? 0) - 2) < 0.1)
        model.hikes = []
        try await wait { groups.posts.count == 3 }
        #expect(groups.posts.last?.miles == 0)

        groups.offline = true
        #expect(await model.setSharesTotals(false, with: "!crew") == false)
        #expect(model.sharesTotals(with: model.hikingGroups[0]))
        groups.offline = false
        #expect(await model.setSharesTotals(false, with: "!crew"))
        #expect(groups.posts.last == .empty)
        let count = groups.posts.count
        model.hikes = [hike(5000, at: now)]
        await model.loadHikingGroups()
        #expect(groups.posts.count == count)
        #expect(model.sharingGroups.isEmpty)
    }

    @Test("Posted again for someone new, and never after it was taken back elsewhere")
    func newcomersAndElsewhere() async throws {
        let groups = FakeGroups()
        let model = try await model(groups)
        #expect(await model.setSharesTotals(true, with: "!crew"))
        await model.loadHikingGroups()
        #expect(groups.posts.count == 1)
        groups.people.insert("sam")
        await model.loadHikingGroups()
        #expect(groups.posts.count == 2)
        groups.records["me"] = .empty
        await model.loadHikingGroups()
        model.hikes = [hike(5000, at: now)]
        await model.loadHikingGroups()
        #expect(groups.posts.count == 2)
    }

    @Test("Totals are this season's, and the board keeps those on it")
    func totals() async throws {
        let groups = FakeGroups()
        let season = Season.current(now)
        groups.records = ["dana": HikingRecord(onBoard: true, season: season, miles: 100, feet: 40_000),
                          "me": HikingRecord(onBoard: false, season: season, miles: 46, feet: 12_300),
                          "old": HikingRecord(onBoard: false, season: "2020-Q1", miles: 7, feet: 7)]
        let model = try await model(groups)
        let group = model.sharingGroups[0]
        #expect(model.totals(of: group)?.miles == 146 && model.totals(of: group)?.feet == 52_300)
        #expect(model.onBoard(in: "!crew") == ["dana"])
    }

    @Test("Planning with a group puts the event on its calendar")
    func planWithGroup() async throws {
        let groups = FakeGroups()
        let model = try await model(groups)
        let plan = TripPlan(template: TripTemplate(trailName: "Lake Blanche"), day: now.addingTimeInterval(86_400), calendar: .current, now: now)
        let progress = await model.createTrip(plan, with: "!crew")
        #expect(progress.eventSaved && groups.events.count == 1)
        #expect(groups.events.first?.1 == progress.eventID && groups.events.first?.2 == "!crew")
    }

    @Test("A shared drawing never starts where the walk did, and a file nested too deep is refused")
    func drawingAndDepth() throws {
        var walk = hike(2000, at: now)
        walk.segments = [(0...40).map { GeoPoint(latitude: 40.6 + Double($0) * 50 / 111_195, longitude: -111.7) }]
        let drawn = HikingModel.sharedRoute(of: walk)
        #expect(drawn.first?.first.map { GeoLine.length([walk.segments[0][0], $0]) > 150 } == true)
        let deep = "<gpx>" + String(repeating: "<a>", count: 40) + String(repeating: "</a>", count: 40)
            + #"<trk><trkseg><trkpt lat="1" lon="1"/><trkpt lat="1.1" lon="1"/></trkseg></trk></gpx>"#
        #expect(throws: (any Error).self) { try GPXReader.read(Data(deep.utf8)) }
    }
}
