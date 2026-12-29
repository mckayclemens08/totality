#if DEBUG
import Foundation
import TotalityUI

extension HealthModel {
    /// Seeds the approved mockup's sample Health ring (`760 left`, `6,204 steps`) in memory only.
    public func applyDebugSample() {
        let now = Date()
        day = HealthDay(date: now, steps: 6_204, activeKilocalories: 420)
        settings.goals.kilocalories = 2_000
        contents.days = [:]
        DebugSampleAssets.healthStepsOverride = "6,204 steps"
        DebugSampleAssets.healthLeftOverride = "760"
        DebugSampleAssets.healthOuterProgressOverride = 0.63
        DebugSampleAssets.healthInnerProgressOverride = 0.62
        reading = .loaded
        phase = .ready
    }
}
#endif
