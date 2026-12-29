#if DEBUG
import Foundation
import TotalityUI

extension HikingModel {
    /// Seeds the approved mockup's sample hike (`Lake Blanche · 6.8 miles`) in memory only.
    public func applyDebugSample() {
        let now = Date()
        hikes = [
            Hike(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000801")!,
                title: "Lake Blanche",
                startedAt: now.addingTimeInterval(-14_400),
                endedAt: now.addingTimeInterval(-3_600),
                seconds: 10_800,
                segments: []
            ),
        ]
        DebugSampleAssets.hikingSubtitleOverride = "6.8 miles"
        phase = .ready
    }
}
#endif
