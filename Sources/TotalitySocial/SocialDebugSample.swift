#if DEBUG
import Foundation
import TotalityUI

extension SocialModel {
    /// Seeds the approved mockup's sample Social post (`Ana Reyes — Sunrise at the pass`) in memory only.
    public func applyDebugSample() {
        usesHomeSample = true
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000401")!
        let post = SocialPost(
            id: id,
            author: "ana_reyes",
            authorName: "Ana Reyes",
            audience: .everyone,
            body: "Sunrise at the pass",
            date: Date().addingTimeInterval(-1200)
        )
        following = [post]
        DebugSampleAssets.sceneOverrides[id.uuidString] = "dawn4"
        phase = .ready
    }
}
#endif
