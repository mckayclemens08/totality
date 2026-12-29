#if DEBUG
import Foundation
import TotalityUI

extension NewsModel {
    /// Seeds the approved mockup's sample News story in memory only.
    public func applyDebugSample() {
        let url = URL(string: "https://example.com/storm")!
        let article = NewsArticle(
            title: "First big storm of the season reaches the Wasatch",
            summary: "Heavy snow expected above 7,000 feet through Friday night.",
            source: "Wasatch Weather",
            url: url,
            date: Date().addingTimeInterval(-1800)
        )
        topStories = [article]
        DebugSampleAssets.sceneOverrides[url.absoluteString] = "storm1"
    }
}
#endif
