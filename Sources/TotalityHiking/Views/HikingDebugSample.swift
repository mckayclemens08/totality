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
            (0...20).map { step in
                GeoPoint(latitude: latitude + degrees * Double(step) / 20, longitude: -111.7240, elevation: 2_010 + Double(step) * 41)
            }
        }
        func trail(_ id: Int, _ name: String, _ degrees: Double, group: UUID? = nil) -> Trail {
            let line = climb(40.6320, degrees)
            return Trail(id: "way/\(id)", name: name, lines: [line], profile: line.compactMap(\.elevation), savedAt: group == nil ? nil : now, groupID: group)
        }
        let winter = HikeGroup(id: UUID(uuidString: "00000000-0000-0000-0000-000000000811")!, name: "Winter")
        let someday = HikeGroup(id: UUID(uuidString: "00000000-0000-0000-0000-000000000812")!, name: "Someday")
        let blanche = trail(801, "Lake Blanche", 0.0982, group: winter.id)
        groups = [winter, someday]
        saved = [blanche, trail(802, "Dog Lake", 0.075, group: winter.id), trail(803, "Kings Peak", 0.375, group: someday.id)]
        var walk: Recording?
        if page == "recording" {
            walk = Recording(startedAt: now.addingTimeInterval(-3_960), trail: blanche)
            walk?.track = TrackBuilder(segments: [climb(40.6320, 0.031)], movingSeconds: 3_960, isPaused: false)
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
        ]
        phase = .ready
        groupHiking = nil
        hikingGroups = [HikingGroup(room: "!crew:sample", name: "Trail Crew", people: ["you", "dana"], me: "you",
                                    records: ["dana": HikingRecord(onBoard: true, season: Season.current(now), miles: 146, feet: 52_300)],
                                    canAddEvents: true)]
    }
}
#endif
