#if DEBUG
import Foundation
import TotalityCore
import TotalityUI

extension HikingModel {
    /// Seeds invented trails and walks in memory only: one completed (`Lake Blanche`), and with `page` one
    /// being recorded ("recording") or one left unfinished ("hike-back"), which `-show hiking -at` opens.
    public func applyDebugSample(at page: String? = nil) {
        debugPage = page
        let now = Date()
        func climb(_ latitude: Double, _ degrees: Double) -> [GeoPoint] {
            // A switchbacking path that climbs, eases off and climbs again, ending 820 m higher.
            let heights: [Double] = [0, 45, 105, 150, 170, 215, 300, 370, 400, 405, 430, 500, 580, 610, 605, 640, 700, 760, 790, 805, 820]
            return heights.enumerated().map { step, height in
                GeoPoint(latitude: latitude + degrees * Double(step) / 20,
                         longitude: -111.7240 + 0.004 * sin(Double(step) * 0.9), elevation: 2_010 + height)
            }
        }
        func trail(_ id: Int, _ name: String, _ degrees: Double, group: UUID? = nil) -> Trail {
            let line = climb(40.6320, degrees)
            return Trail(id: "way/\(id)", name: name, lines: [line], profile: line.compactMap(\.elevation), savedAt: group == nil ? nil : now, groupID: group)
        }
        let winter = HikeGroup(id: UUID(uuidString: "00000000-0000-0000-0000-000000000811")!, name: "Winter")
        let someday = HikeGroup(id: UUID(uuidString: "00000000-0000-0000-0000-000000000812")!, name: "Someday")
        let blanche = trail(801, "Lake Blanche", 0.0982, group: winter.id)
        allGroups = [winter, someday]
        allSaved = [blanche, trail(802, "Dog Lake", 0.075, group: winter.id), trail(803, "Kings Peak", 0.375, group: someday.id)]
        var walk: Recording?
        if page == "recording" {
            walk = Recording(startedAt: now.addingTimeInterval(-3_960), trail: blanche)
            walk?.track = TrackBuilder(segments: [climb(40.6320, 0.031)], movingSeconds: 3_960, isPaused: false)
            walk?.track.markDebugFix(at: now)
        }
        setDebug(nearby: [blanche, trail(804, "Bells Canyon", 0.067), trail(805, "Donut Falls", 0.045)], recording: walk, at: now)
        if page == "hike-back" {
            setDebugRecoverable(RecordingDraft(startedAt: now.addingTimeInterval(-4_000), updatedAt: now.addingTimeInterval(-60),
                                               trail: blanche, segments: [climb(40.6320, 0.031)], movingSeconds: 3_900))
        }
        // Out and back, about 6.8 miles.
        let out = climb(40.6320, 0.0492)
        hikes = [
            Hike(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000801")!,
                title: "Lake Blanche",
                startedAt: now.addingTimeInterval(-14_400),
                endedAt: now.addingTimeInterval(-3_600),
                seconds: 10_800,
                segments: [out + out.reversed()]
            ),
            Hike(id: UUID(uuidString: "00000000-0000-0000-0000-000000000802")!, title: "Mount Olympus",
                 startedAt: now.addingTimeInterval(-13 * 86_400), endedAt: now.addingTimeInterval(-13 * 86_400 + 15_300),
                 seconds: 15_000, segments: [climb(40.6520, 0.0535) + climb(40.6520, 0.0535).reversed()]),
            Hike(id: UUID(uuidString: "00000000-0000-0000-0000-000000000803")!, title: "Living Room",
                 startedAt: now.addingTimeInterval(-21 * 86_400), endedAt: now.addingTimeInterval(-21 * 86_400 + 5_400),
                 seconds: 5_200, segments: [climb(40.7620, 0.0165) + climb(40.7620, 0.0165).reversed()]),
        ]
        phase = .ready
        debugBoard = [("Dana", 2_892), ("Sam", 3_040), ("Priya", 3_063), ("You", 3_207)].enumerated().map { place, entry in
            BoardEntry(rank: place + 1, timeID: UUID(), handle: entry.0.lowercased(), displayName: entry.0, seconds: entry.1, mine: entry.0 == "You")
        }
        groupHiking = nil
        hikingGroups = [HikingGroup(room: "!crew:sample", name: "Trail Crew", people: ["you", "dana"], me: "you",
                                    records: ["dana": HikingRecord(onBoard: true, season: Season.current(now), miles: 146, feet: 52_300)],
                                    canAddEvents: true)]
    }

    /// First time, loading, offline and couldn't load, over the sample.
    public func applyDebugState(_ state: String) {
        switch state {
        case "empty":
            allSaved = []
            hikes = []
            allGroups = []
            hikingGroups = []
            setDebugNearby(.idle, emptied: true)
        case "offline": setDebugNearby(.offline)
        case "failed": setDebugNearby(.failed)
        case "loading": phase = .loading
        default: break
        }
    }
}
#endif
