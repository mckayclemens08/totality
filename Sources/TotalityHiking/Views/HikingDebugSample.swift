#if DEBUG
import Foundation
import TotalityUI

extension HikingModel {
    /// Seeds the approved mockup's sample hike (`Lake Blanche · 6.8 miles`) in memory only.
    public func applyDebugSample() {
        let now = Date()
        // Real GPS track spanning ~6.8 miles (10.94 km) out-and-back at Lake Blanche.
        let track: [GeoPoint] = [
            GeoPoint(latitude: 40.6320, longitude: -111.7240, elevation: 2_010),
            GeoPoint(latitude: 40.6812, longitude: -111.7240, elevation: 2_720),
            GeoPoint(latitude: 40.6320, longitude: -111.7240, elevation: 2_010),
        ]
        hikes = [
            Hike(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000801")!,
                title: "Lake Blanche",
                startedAt: now.addingTimeInterval(-14_400),
                endedAt: now.addingTimeInterval(-3_600),
                seconds: 10_800,
                segments: [track]
            ),
        ]
        phase = .ready
    }
}
#endif
